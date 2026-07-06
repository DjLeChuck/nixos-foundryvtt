import Gio from "gi://Gio";
import GLib from "gi://GLib";
import GObject from "gi://GObject";
import St from "gi://St";
import * as PanelMenu from "resource:///org/gnome/shell/ui/panelMenu.js";
import * as PopupMenu from "resource:///org/gnome/shell/ui/popupMenu.js";
import {
  gettext as _,
} from "resource:///org/gnome/shell/extensions/extension.js";

import { SystemdClient } from "./systemdClient.js";
import { InstanceMenuItem } from "./instanceItem.js";

export const FoundryIndicator = GObject.registerClass(
  class FoundryIndicator extends PanelMenu.Button {
    _init(extensionPath) {
      // 0.5 centers the popup menu under the button instead of anchoring
      // it to the button's left edge (which made it hug the right side of
      // the screen, since this indicator sits in the right-hand status
      // area).
      super._init(0.5, "FoundryVTT Instances");

      // Panel buttons get horizontal padding from the theme's
      // .panel-button style by default; these two custom properties are
      // gnome-shell's documented hook for shrinking that. A blanket
      // `padding: 0` also zeroes the *vertical* padding that keeps the
      // button as tall as the panel, which squishes the icon to fit a
      // too-short box instead — so only the horizontal ones are touched.
      this.style = "-natural-hpadding: 0px; -minimum-hpadding: 0px;";

      // A bare .system-status-icon added directly to a panel button gets
      // extra padding/margin meant for a lone icon (gnome-shell's own
      // stylesheet: "#panel .panel-button .system-status-icon"); wrapping
      // it in the same indicators box the built-in indicators use routes
      // it through "...panel-status-indicators-box > .system-status-icon"
      // instead, which zeroes that. The inline style below re-adds a
      // small amount of breathing room on top of that zero (inline style
      // wins over the stylesheet rule).
      const iconPath = GLib.build_filenamev([
        extensionPath,
        "icons",
        "fvtt-d20.png",
      ]);
      const icon = new St.Icon({
        gicon: Gio.icon_new_for_string(iconPath),
        style_class: "system-status-icon",
        style: "padding: 3px;",
      });
      const box = new St.BoxLayout({
        style_class: "panel-status-indicators-box",
      });
      box.add_child(icon);
      this.add_child(box);

      this._items = new Map(); // unitName -> InstanceMenuItem
      this._placeholder = new PopupMenu.PopupMenuItem(
        _("No FoundryVTT instances found"),
        { reactive: false },
      );

      this._client = new SystemdClient();
      this._changedId = this._client.connect("changed", () => this._rebuild());
      this._rebuild();
    }

    _rebuild() {
      const instances = this._client.getInstances();

      if (instances.length === 0) {
        for (const item of this._items.values()) item.destroy();
        this._items.clear();

        if (!this._placeholder.get_parent())
          this.menu.addMenuItem(this._placeholder);
        return;
      }

      if (this._placeholder.get_parent())
        this.menu.box.remove_child(this._placeholder);

      // instances is already sorted by name (SystemdClient.getInstances());
      // inserting new items at their index keeps the menu in that order
      // even as instances come and go, without having to reorder items
      // that are already correctly placed.
      const seen = new Set();
      for (const [index, instance] of instances.entries()) {
        seen.add(instance.unitName);

        let item = this._items.get(instance.unitName);
        if (!item) {
          item = new InstanceMenuItem(instance, this._client);
          this._items.set(instance.unitName, item);
          this.menu.addMenuItem(item, index);
        } else {
          item.update(instance);
        }
      }

      for (const [unitName, item] of Array.from(this._items.entries())) {
        if (!seen.has(unitName)) {
          item.destroy();
          this._items.delete(unitName);
        }
      }
    }

    destroy() {
      if (this._changedId) {
        this._client.disconnect(this._changedId);
        this._changedId = null;
      }
      this._client.destroy();
      super.destroy();
    }
  },
);
