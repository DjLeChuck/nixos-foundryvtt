import Clutter from "gi://Clutter";
import Gio from "gi://Gio";
import GObject from "gi://GObject";
import St from "gi://St";
import * as PopupMenu from "resource:///org/gnome/shell/ui/popupMenu.js";
import {
  gettext as _,
} from "resource:///org/gnome/shell/extensions/extension.js";

// Falls back to Title Case for any systemd state we don't have a
// translated label for, so an unrecognized value still reads consistently
// with the others ("Running", "Stopped", ...) instead of showing up raw
// (e.g. systemd's own "activating").
function titleCase(str) {
  return str
    .replace(/[-_]+/g, " ")
    .replace(/\b\w/g, (c) => c.toUpperCase());
}

// Maps systemd's ActiveState (and SubState for the "failed" case) to a
// status icon, a human label and which action button to show. -symbolic
// icons are monochrome by design (they follow the theme's foreground
// color, never their own hue), so the color has to be forced explicitly to
// tell states apart at a glance.
function describeState(activeState, subState) {
  if (activeState === "active")
    return {
      icon: "object-select-symbolic",
      label: _("Running"),
      action: "stop",
      color: "#26a269",
    };
  if (activeState === "failed" || subState === "failed")
    return {
      icon: "dialog-error-symbolic",
      label: _("Crashed"),
      action: "start",
      color: "#c01c28",
    };
  if (activeState === "inactive")
    return {
      icon: "media-playback-stop-symbolic",
      label: _("Stopped"),
      action: "start",
      color: null,
    };

  const transientLabels = {
    activating: _("Activating"),
    deactivating: _("Deactivating"),
    reloading: _("Reloading"),
    maintenance: _("Maintenance"),
  };
  const label = transientLabels[activeState] ?? titleCase(activeState ?? "");

  return {
    icon: "content-loading-symbolic",
    label,
    action: null,
    color: "#e5a50a",
  };
}

export const InstanceMenuItem = GObject.registerClass(
  class InstanceMenuItem extends PopupMenu.PopupBaseMenuItem {
    _init(instance, client) {
      super._init({ reactive: true, can_focus: false });

      this._client = client;
      this._unitName = instance.unitName;

      this._icon = new St.Icon({
        style_class: "popup-menu-icon",
        icon_size: 16,
      });
      this.add_child(this._icon);

      this._label = new St.Label({
        text: instance.name,
        x_expand: true,
        y_align: Clutter.ActorAlign.CENTER,
      });
      this.add_child(this._label);

      this._actionButton = new St.Button({
        style_class: "button",
        can_focus: true,
        x_align: Clutter.ActorAlign.END,
      });
      this._actionButton.connect("clicked", () => this._onActionClicked());
      this.add_child(this._actionButton);

      // The action button consumes its own clicks (St.Button stops the
      // event there), so this only fires for clicks elsewhere on the row
      // — in practice, the name/icon area.
      this.connect("activate", () => this._onActivate());

      this.update(instance);
    }

    update(instance) {
      const state = describeState(instance.activeState, instance.subState);

      this._icon.icon_name = state.icon;
      this._icon.style = state.color ? `color: ${state.color};` : null;
      this._label.text = `${instance.name} - ${state.label}`;
      this._pendingAction = state.action;
      this._port = instance.port;

      this._actionButton.reactive = state.action !== null;
      this._actionButton.label = state.action === "stop" ? _("Stop") : _("Start");
    }

    _onActionClicked() {
      if (this._pendingAction === "stop") this._client.stopUnit(this._unitName);
      else if (this._pendingAction === "start")
        this._client.startUnit(this._unitName);
    }

    _onActivate() {
      if (this._port)
        Gio.AppInfo.launch_default_for_uri(
          `http://127.0.0.1:${this._port}/`,
          null,
        );
    }
  },
);
