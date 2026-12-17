# Sandboxen

Eine Sandbox ist ein Ordner unter `~/sandboxes/<name>`. Programme, die darin laufen, sehen **nur diesen Ordner** und **die Software aus seiner `.sandbox/config.nix`**. Dein Home, deine Dotfiles, andere Sandboxen, das `/etc` des Rechners, alle anderen `/nix/store`-Pfade und `nix` selbst sind dort nicht vorhanden.

Technisch ist das eine Isolation über [bubblewrap](https://github.com/containers/bubblewrap) (Linux-Namespaces), keine VM. Die Logik steckt zentral in `sandbox.nix`. Eine Änderung dort gilt nach `rebuild` für alle Sandboxen.

## Befehle

```bash
sandbox new kunde-a              # ~/sandboxes/kunde-a anlegen
sandbox list                     # alle Sandboxen anzeigen
sandbox kunde-a                  # fish in der Sandbox öffnen, raus mit `exit`
sandbox kunde-a -- aws s3 ls     # einzelnen Befehl in der Sandbox ausführen
sandbox                          # Sandbox des aktuellen Ordners öffnen (nur unter ~/sandboxes/<name>/)
```

## Shell

In jeder Sandbox läuft **fish mit deinem oh-my-posh-Theme** (`modules/console/oh-my-posh/theme/atomic.omp.json`). Vorne im Prompt steht zusätzlich ein Schloss mit dem Namen der Sandbox, zum Beispiel ` kunde-a`. Daran erkennst du, dass du drin bist. Auch der Hostname in der Sandbox ist der Name.

- Das Theme wird beim `rebuild` übernommen. Änderungen daran wirken in der Sandbox also erst nach `rebuild`, anders als draußen.
- Deine übrige Fish-Konfiguration fehlt in der Sandbox, also Funktionen wie `ranger-cd`, Aliase und atuin.
- Eigene Einstellungen pro Sandbox gehören nach `.sandbox-home/.config/fish/config.fish`. Nur den Prompt kannst du dort nicht ändern, weil er erst nach dieser Datei gesetzt wird.
- Git-Infos im Prompt erscheinen nur, wenn `git` in `config.nix` eingetragen ist.

## Aufbau

```
~/sandboxes/kunde-a/
├── .sandbox/
│   ├── config.nix     ← Software + Netzwerk (in der Sandbox nur lesbar)
│   └── result         ← gebaute Umgebung (schützt sie vor `cleanup`)
├── .sandbox-home/     ← HOME in der Sandbox (Configs, Credentials)
└── ...                ← deine Dateien, geklonte Repos usw.
```

| In der Sandbox | |
|---|---|
| der Sandbox-Ordner | lesen und schreiben (außer `.sandbox/`: nur lesen) |
| `HOME` | `.sandbox-home/` |
| `/nix/store` | nur die Pakete aus `config.nix`, die Grundausstattung (siehe unten) und fish/oh-my-posh, jeweils mit Abhängigkeiten |
| `/etc` | nur eine erzeugte `passwd`/`group` mit deinem Benutzer; bei Netzwerk zusätzlich `resolv.conf` und `hosts` des Rechners (nur lesbar) |
| `/dev`, `/proc` | minimal: kein USB, kein YubiKey, keine GPU, kein Sound |
| `/tmp` | leer und flüchtig |
| `/run` | leer |
| `/bin/sh`, `/usr/bin/env` | Symlinks auf bash bzw. env aus der Sandbox, damit Skripte mit `#!/bin/sh` oder `#!/usr/bin/env` laufen |
| alles andere | nicht vorhanden |

Ordner oberhalb der Sandbox, also `/home`, `/home/<user>` und `~/sandboxes`, gibt es nur als **leere Gerüste**. Sie sind nötig, damit die Sandbox in der Sandbox denselben Pfad hat wie draußen. Darin liegt jeweils nur der Unterordner, der zur Sandbox führt. Deine echten Dateien sind dort nicht.

## Software hinzufügen

`~/sandboxes/<name>/.sandbox/config.nix` **von außen** bearbeiten:

```nix
packages = with pkgs; [
  python3
  awscli2
  git
];
```

Paketnamen findest du auf <https://search.nixos.org/packages>. Die Änderung greift beim nächsten `sandbox <name>`. Die Pakete kommen aus demselben nixpkgs wie das System, `update` + `rebuild` aktualisiert also auch die Sandboxen. Die Overlays des Systems gelten hier aber nicht, `pkgs.unstable.*` gibt es in `config.nix` also nicht.

In der Sandbox selbst lässt sich keine Software installieren, weil es dort kein `nix` gibt. Projektabhängigkeiten wie `pip install` (in einem `.venv`) oder `npm install` lassen sich installieren und landen im Sandbox-Ordner. Sie brauchen dafür aber Netzwerk. Pakete mit **vorkompilierten Binaries** laufen über nix-ld (siehe [Vorkompilierte Binaries](#vorkompilierte-binaries)).

Immer dabei: fish, bash, coreutils, findutils, grep, sed, awk, diff, less, CA-Zertifikate.

## Vorkompilierte Binaries

Viele `pip`-Wheels, npm-Pakete mit nativen Binaries (z. B. `@pnpm/exe`, das pnpm bei einem `packageManager`-Eintrag selbst lädt) und heruntergeladene Tools erwarten den Loader `/lib64/ld-linux-x86-64.so.2`. Den gibt es auf NixOS nicht. In jeder Sandbox liegt dort deshalb [nix-ld](https://github.com/nix-community/nix-ld), das solche Programme mit dem Loader und den Bibliotheken aus Nix startet. Immer dabei sind libstdc++, openssl und zlib.

Meldet ein Programm eine fehlende Bibliothek (`error while loading shared libraries: libfoo.so`), trägst du das passende Paket in `config.nix` ein:

```nix
libraries = with pkgs; [
  libxml2
];
```

Programme, die weitere feste Pfade wie `/usr/lib/…` erwarten, laufen trotzdem nicht. Dann hilft nur, das Tool selbst unter `packages` einzutragen.

## Netzwerk

In `config.nix`:

- **`allowNetwork = true;`** (Standard): dasselbe Netzwerk wie der Rechner, also Internet, LAN, VPN **und Dienste auf `localhost`** (Docker-Ports, lokale Datenbanken usw.). Programme könnten Daten aus der Sandbox hochladen.
- **`allowNetwork = false;`**: kein Netzwerk. Nur `127.0.0.1` innerhalb der Sandbox selbst funktioniert.

Ein typischer Ablauf: mit `true` die Abhängigkeiten holen, dann auf `false` stellen.

## Beispiel: AWS CLI

`awscli2` in `packages` eintragen. Die CLI nutzt `.sandbox-home/.aws/` der jeweiligen Sandbox, **nicht** dein normales `~/.aws`. Jede Sandbox hat also eigene Profile, und Kunde B sieht die Credentials von Kunde A nicht.

```bash
sandbox kunde-a
aws configure                      # Access Keys, oder:
aws configure sso
aws sso login --use-device-code    # in der Sandbox gibt es keinen Browser
```

Bei `--use-device-code` zeigt die CLI einen Link und einen Code an. Den Link öffnest du außerhalb im normalen Browser.

- **Niemals Zugangsdaten in `config.nix` schreiben.** Sie würden im Nix-Store landen, und den kann jeder Benutzer lesen. Dasselbe gilt für Dateipfade: Ein relativer Pfad wie `./datei` in `config.nix` kopiert diese Datei in den Store.
- Wenn möglich, SSO oder kurzlebige Credentials statt dauerhafter Access Keys verwenden.

## Git und fremde Repos

Git wird für die Sandbox nicht gebraucht. Zum Klonen in der Sandbox trägst du `git` ein, für SSH-Remotes auch `openssh`. Git-Config und SSH-Keys liegen dann in `.sandbox-home/`, dein normales `~/.ssh` ist nicht sichtbar.

## Projekt-Flakes

In der Sandbox gibt es weder `nix` noch `direnv`, also kein `nix develop` und kein `use flake`. Stattdessen trägst du Repos mit eigenem `flake.nix` in `config.nix` ein, die Pfade relativ zum Sandbox-Ordner:

```nix
flakes = [
  ".sandbox-home/dev/mein-projekt"
  ".sandbox-home/dev/anderes-projekt"
];
```

Bei jedem `sandbox <name>` werden die Pakete aus `devShells.<system>.default` dieser Flakes gebaut und kommen zur Software aus `packages` dazu, mit den Versionen aus dem `flake.lock` des Projekts. Nach einem `git pull` mit geänderter `flake.nix` reicht es also, die Sandbox neu zu starten.

- Übernommen werden nur die **Pakete**. `shellHook` und Umgebungsvariablen der devShell gelten nicht.
- Nur `flake.nix` und `flake.lock` werden gelesen, kein Quellcode landet im Store. Flakes, die weitere Dateien aus dem Repo importieren (`./nix/shell.nix` o. ä.), funktionieren deshalb nicht. Ihre Pakete trägst du dann von Hand in `packages` ein.
- Gibt es dasselbe Programm mehrfach (aus `packages` und einer Flake oder aus zwei Flakes), gewinnt `packages`, danach die Flakes in der angegebenen Reihenfolge. Brauchen zwei Projekte verschiedene Versionen, gib jedem eine eigene Sandbox.
- Die `flake.nix` ist in der Sandbox beschreibbar, wird aber draußen ausgewertet. Deshalb läuft das im **pure mode**: Die Auswertung kann keine Dateien außerhalb der Flake lesen und keine Befehle ausführen, Builds laufen in Nix' eigener Build-Sandbox, und `nixConfig` aus der Flake wird ignoriert. Pfade, die aus dem Sandbox-Ordner herausführen (auch über Symlinks), lehnt `sandbox` ab. Gegen Lücken in Nix selbst schützt das nicht.

Führe fremde Flakes **nicht außerhalb** der Sandbox aus, also kein `nix develop` oder `nix run` im geklonten Ordner. Dasselbe gilt für alle anderen Dateien in der Sandbox, die Programme draußen ausführen könnten, siehe [Sicherheit](#sicherheit-sandbox-ordner-von-außen).

## Sicherheit: Sandbox-Ordner von außen

Der Sandbox-Ordner ist **innerhalb** der Sandbox beschreibbar. Alles darin kann also von Code aus der Sandbox stammen oder verändert worden sein. Wird so eine Datei **draußen** von einem Programm gelesen, das sie als Anweisung versteht, läuft der Code ohne Sandbox und mit vollem Zugriff auf deinen Rechner.

Beispiele:

- **Git:** Eine `.git/config` mit `core.fsmonitor = "<befehl>"` führt den Befehl bei jedem `git status` aus. Das gilt für den Sandbox-Ordner und für jedes geklonte Repo darin.
- **Editoren:** `.vscode/` und `.zed/` (Tasks, Terminal-Profile, Pfade zu Tools), Git-Integration, Language Server, die ein `.venv/bin/python` oder `node_modules/.bin/…` aus dem Projekt starten.
- **direnv:** `.envrc` nach `direnv allow`.

Deshalb gilt: **`~/sandboxes/*` ist draußen nicht vertrauenswürdig.**

- Git-Befehle für Sandbox-Repos **nur in der Sandbox** ausführen.
- Der Fish-Prompt draußen ruft unter `~/sandboxes` weder Git noch Sprach-Tools (node, python, rust, .NET usw.) auf. Dafür sorgt `exclude_folders` in den entsprechenden Segmenten von `modules/console/oh-my-posh/theme/atomic.omp.json`. Der Prompt in der Sandbox selbst zeigt alles weiterhin an.
- **Das gilt nur für Pfade, die wirklich mit `~/sandboxes/` beginnen.** oh-my-posh löst keine Symlinks auf. Lege also **keine Symlinks** auf Sandbox-Ordner an, zum Beispiel `~/projekte/kunde-a -> ~/sandboxes/kunde-a`. Ein `cd` über so einen Link würde Git wieder draußen ausführen. Code aus der Sandbox kann solche Links nicht selbst anlegen.
- Kein `direnv allow`, `nix develop` oder `nix run` in Sandbox-Ordnern. Für Projekt-Flakes gibt es `flakes` in `config.nix` (siehe [Projekt-Flakes](#projekt-flakes)).

## Editoren (Zed, VS Code)

Der Editor läuft **außerhalb** der Sandbox, mit allen Risiken aus dem Abschnitt oben. Integriertes Terminal, Git-Integration, Language Server, Extensions und Tasks laufen ohne Isolation.

Wenn du einen Sandbox-Ordner im Editor öffnest:

- **VS Code:** Den Ordner im **eingeschränkten Modus** öffnen, also bei "Do you trust the authors?" auf *No* klicken. Dann laufen keine Tasks, keine Workspace-Einstellungen aus `.vscode/` und keine Extensions, die Code ausführen.
- **Zed:** Zed fragt nicht nach Vertrauen. Liegen im Ordner `.zed/`-Einstellungen, die du nicht selbst geschrieben hast, solltest du ihn nicht in Zed öffnen.
- **Keine Interpreter oder Tools aus dem Projekt** im Editor auswählen, zum Beispiel `.venv/bin/python`. Die Datei kann aus der Sandbox heraus ausgetauscht worden sein.
- **Terminal:** Im Editor-Terminal `sandbox` eingeben, das öffnet die Sandbox des Ordners. Lege dafür keine Terminal-Einstellungen in `.vscode/` oder `.zed/` im Sandbox-Ordner an, denn Code aus der Sandbox könnte sie umschreiben.

`sandbox` ohne Argument klappt nur, wenn der Ordner unter `~/sandboxes/<name>/` liegt, sonst zeigt der Befehl nur die Hilfe an.

## Grenzen

- Grafische Programme laufen in der Sandbox nicht, weil kein Wayland/X11 freigegeben ist.
- **Vorkompilierte Binaries** laufen nur, wenn ihnen Loader und Bibliotheken reichen (siehe [oben](#vorkompilierte-binaries)). Feste FHS-Pfade wie `/usr/lib/…` gibt es nicht.
- **Keine Hardware:** kein USB, keine GPU, kein Sound. Damit geht auch **kein YubiKey**, also kein SSH und keine Git-Signatur mit dem Key aus der Sandbox.
- **Kein SSH-Agent** vom Rechner. SSH-Keys für die Sandbox liegen in `.sandbox-home/.ssh/`.
- Bei `allowNetwork = true` gibt es keine Netzwerk-Isolation (kein Filtern nach Domains, `localhost` ist erreichbar).
- Namespaces sind keine VM. Gegen Lücken im Kernel schützt die Sandbox nicht.
- **Keine verschachtelten Namespaces:** Programme in der Sandbox können keine eigenen User-Namespaces anlegen (`--disable-userns`), das verkleinert die Angriffsfläche des Kernels. Tools, die selbst eine Sandbox aufbauen wollen (z. B. `bwrap`, `podman`, Chromium/Electron), laufen darin deshalb nicht.

## Warum so gebaut

- **`config.nix` statt eigenem Flake pro Sandbox:** Ein Flake im Sandbox-Ordner würde bei `nix run` den ganzen Ordner in den Store kopieren, inklusive `.sandbox-home/`-Credentials. Der Store ist für alle Benutzer lesbar. `sandbox` importiert nur die eine Datei `config.nix`.
- **Projekt-Flakes draußen auswerten statt `nix` in der Sandbox:** `nix` in der Sandbox bräuchte den Socket des Nix-Daemons. Weil dein Benutzer in `trusted-users` steht, könnte Code aus der Sandbox darüber z. B. `--option sandbox false` setzen und Builds ohne Isolation starten. Außerdem wären neu gebaute Store-Pfade in der Sandbox gar nicht sichtbar.
- **`.sandbox/` schreibgeschützt:** Sonst könnte Code in der Sandbox seine eigene Konfiguration umschreiben, zum Beispiel Netzwerk an, und beim nächsten Start mehr Rechte bekommen. Das schützt nur die Sandbox-Konfiguration. Andere Dateien im Ordner, die Programme draußen lesen, bleiben ein Risiko (siehe [Sicherheit](#sicherheit-sandbox-ordner-von-außen)).
- **`.sandbox/result`:** Das ist eine GC-Root, damit `cleanup` die Umgebung nicht löscht und der nächste Start nicht neu bauen muss.
