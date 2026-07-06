{ lib, stdenvNoCC, gnome-shell, gettext }:

stdenvNoCC.mkDerivation {
  pname = "gnome-shell-extension-foundryvtt-instances";
  version = "0.1.0";

  src = ./.;

  nativeBuildInputs = [ gettext ];

  dontBuild = true;
  dontConfigure = true;

  installPhase = ''
    runHook preInstall

    uuid="foundryvtt-instances@djlechuck.github.io"
    domain="foundryvtt-instances"
    dest="$out/share/gnome-shell/extensions/$uuid"
    mkdir -p "$dest"

    cp extension.js indicator.js instanceItem.js systemdClient.js "$dest"/
    mkdir -p "$dest/icons"
    cp icons/fvtt-d20.png "$dest/icons/"

    for po in po/*.po; do
      lang=$(basename "$po" .po)
      mkdir -p "$dest/locale/$lang/LC_MESSAGES"
      msgfmt "$po" -o "$dest/locale/$lang/LC_MESSAGES/$domain.mo"
    done

    substitute metadata.json "$dest/metadata.json" \
      --subst-var-by SHELL_VERSION "${lib.versions.major gnome-shell.version}"

    runHook postInstall
  '';

  passthru.extensionUuid = "foundryvtt-instances@djlechuck.github.io";

  meta = {
    description = "GNOME Shell top-bar indicator for FoundryVTT systemd instances (status + start/stop)";
    homepage = "https://github.com/DjLeChuck/nixos-foundryvtt";
    license = lib.licenses.mit;
    platforms = lib.platforms.linux;
  };
}
