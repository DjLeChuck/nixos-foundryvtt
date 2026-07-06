import * as Main from "resource:///org/gnome/shell/ui/main.js";
import { Extension } from "resource:///org/gnome/shell/extensions/extension.js";

import { FoundryIndicator } from "./indicator.js";

export default class FoundryVTTInstancesExtension extends Extension {
  enable() {
    this._indicator = new FoundryIndicator(this.path);
    Main.panel.addToStatusArea(this.uuid, this._indicator);
  }

  disable() {
    this._indicator?.destroy();
    this._indicator = null;
  }
}
