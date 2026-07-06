import Gio from "gi://Gio";
import GLib from "gi://GLib";
import GObject from "gi://GObject";

const BUS_NAME = "org.freedesktop.systemd1";
const MANAGER_PATH = "/org/freedesktop/systemd1";
const UNIT_IFACE = "org.freedesktop.systemd1.Unit";
const SERVICE_IFACE = "org.freedesktop.systemd1.Service";
const UNIT_GLOB = "foundryvtt-*.service";
const POLL_INTERVAL_SECONDS = 10;

// Reads the --port=NNNN argument straight out of the unit's configured
// ExecStart (org.freedesktop.systemd1.Service, signature a(sasbttttuii): one
// tuple per ExecStart= line, [path, argv, ...]) instead of relying on Nix
// config, staying consistent with discovering everything via systemd alone.
function extractPort(execStart) {
  const argv = execStart?.[0]?.[1];
  if (!argv) return null;

  for (const arg of argv) {
    const match = /^--port=(\d+)$/.exec(arg);
    if (match) return Number(match[1]);
  }

  return null;
}

const ManagerIface = `<node>
  <interface name="org.freedesktop.systemd1.Manager">
    <method name="Subscribe"/>
    <method name="ListUnitFilesByPatterns">
      <arg type="as" direction="in"/>
      <arg type="as" direction="in"/>
      <arg type="a(ss)" direction="out"/>
    </method>
    <method name="LoadUnit">
      <arg type="s" direction="in"/>
      <arg type="o" direction="out"/>
    </method>
    <method name="StartUnit">
      <arg type="s" direction="in"/>
      <arg type="s" direction="in"/>
      <arg type="o" direction="out"/>
    </method>
    <method name="StopUnit">
      <arg type="s" direction="in"/>
      <arg type="s" direction="in"/>
      <arg type="o" direction="out"/>
    </method>
    <signal name="UnitNew">
      <arg type="s"/>
      <arg type="o"/>
    </signal>
    <signal name="UnitRemoved">
      <arg type="s"/>
      <arg type="o"/>
    </signal>
  </interface>
</node>`;

const ManagerProxy = Gio.DBusProxy.makeProxyWrapper(ManagerIface);

// Discovers foundryvtt-*.service units purely via systemd's D-Bus API (never
// reads Nix config) so this stays in sync with whatever units actually exist.
export const SystemdClient = GObject.registerClass(
  {
    Signals: { changed: {} },
  },
  class SystemdClient extends GObject.Object {
    _init() {
      super._init();
      this._units = new Map(); // unitName -> {proxy, changedId, activeState, subState}

      this._manager = new ManagerProxy(
        Gio.DBus.system,
        BUS_NAME,
        MANAGER_PATH,
        (proxy, error) => {
          if (error) {
            logError(
              error,
              "foundryvtt-instances: failed to connect to systemd1.Manager",
            );
            return;
          }

          // Subscribe() lifts systemd's default rate-limiting of unit
          // change notifications for clients that never asked for them.
          this._manager.SubscribeRemote((result, subscribeError) => {
            if (subscribeError)
              logError(
                subscribeError,
                "foundryvtt-instances: Subscribe() failed",
              );
          });
          this._newId = this._manager.connectSignal("UnitNew", () =>
            this._refresh(),
          );
          this._removedId = this._manager.connectSignal("UnitRemoved", () =>
            this._refresh(),
          );
          this._refresh();
        },
      );

      this._pollId = GLib.timeout_add_seconds(
        GLib.PRIORITY_DEFAULT,
        POLL_INTERVAL_SECONDS,
        () => {
          this._refresh();
          return GLib.SOURCE_CONTINUE;
        },
      );
    }

    _refresh() {
      // ListUnitsByPatterns only returns units systemd already has loaded
      // in memory, which excludes any instance never started (or garbage
      // collected back to unloaded after being stopped) — exactly the
      // common case with autoStart = false. ListUnitFilesByPatterns lists
      // the actual unit files on disk instead, so a never-started instance
      // still shows up; LoadUnit then loads it (without starting it) so we
      // can read its live ActiveState/SubState.
      this._manager.ListUnitFilesByPatternsRemote(
        [],
        [UNIT_GLOB],
        ([files], error) => {
          if (error) {
            logError(
              error,
              "foundryvtt-instances: ListUnitFilesByPatterns failed",
            );
            return;
          }

          const seen = new Set();
          for (const [path] of files) {
            const name = GLib.path_get_basename(path);
            seen.add(name);
            this._loadAndTrack(name);
          }
          for (const id of Array.from(this._units.keys())) {
            if (!seen.has(id)) this._untrackUnit(id);
          }
          this.emit("changed");
        },
      );
    }

    _loadAndTrack(name) {
      if (this._units.has(name)) return;

      this._manager.LoadUnitRemote(name, ([unitPath], error) => {
        if (error) {
          logError(error, `foundryvtt-instances: LoadUnit(${name}) failed`);
          return;
        }

        this._trackUnit(name, unitPath);
      });
    }

    _trackUnit(id, unitPath) {
      if (this._units.has(id)) return;

      const proxy = Gio.DBusProxy.new_for_bus_sync(
        Gio.BusType.SYSTEM,
        Gio.DBusProxyFlags.NONE,
        null,
        BUS_NAME,
        unitPath,
        UNIT_IFACE,
        null,
      );
      // ExecStart is fixed at unit load time (it's what's configured, not
      // runtime state), so it's read once here rather than kept live.
      const serviceProxy = Gio.DBusProxy.new_for_bus_sync(
        Gio.BusType.SYSTEM,
        Gio.DBusProxyFlags.NONE,
        null,
        BUS_NAME,
        unitPath,
        SERVICE_IFACE,
        null,
      );
      const entry = {
        proxy,
        activeState: proxy.get_cached_property("ActiveState")?.unpack(),
        subState: proxy.get_cached_property("SubState")?.unpack(),
        port: extractPort(
          serviceProxy.get_cached_property("ExecStart")?.deep_unpack(),
        ),
      };
      entry.changedId = proxy.connect("g-properties-changed", () => {
        entry.activeState =
          proxy.get_cached_property("ActiveState")?.unpack() ??
          entry.activeState;
        entry.subState =
          proxy.get_cached_property("SubState")?.unpack() ?? entry.subState;
        this.emit("changed");
      });
      this._units.set(id, entry);
      this.emit("changed");
    }

    _untrackUnit(id) {
      const entry = this._units.get(id);
      if (entry) entry.proxy.disconnect(entry.changedId);

      this._units.delete(id);
    }

    getInstances() {
      return Array.from(this._units.entries())
        .map(([unitName, entry]) => ({
          unitName,
          name: unitName.replace(/^foundryvtt-/, "").replace(/\.service$/, ""),
          activeState: entry.activeState,
          subState: entry.subState,
          port: entry.port,
        }))
        .sort((a, b) => a.name.localeCompare(b.name));
    }

    startUnit(unitName) {
      this._manager.StartUnitRemote(unitName, "replace", (result, error) => {
        if (error)
          logError(
            error,
            `foundryvtt-instances: StartUnit(${unitName}) failed`,
          );
      });
    }

    stopUnit(unitName) {
      this._manager.StopUnitRemote(unitName, "replace", (result, error) => {
        if (error)
          logError(error, `foundryvtt-instances: StopUnit(${unitName}) failed`);
      });
    }

    destroy() {
      if (this._pollId) {
        GLib.source_remove(this._pollId);
        this._pollId = null;
      }
      if (this._newId) this._manager.disconnectSignal(this._newId);
      if (this._removedId) this._manager.disconnectSignal(this._removedId);

      for (const id of Array.from(this._units.keys())) this._untrackUnit(id);
    }
  },
);
