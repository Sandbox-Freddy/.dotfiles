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

In jeder Sandbox läuft **fish mit deinem oh-my-posh-Theme** (`modules/console/oh-my-posh/theme/atomic.omp.json`). Vorne im Prompt steht zusätzlich ein Schloss mit dem Namen der Sandbox, zum Beispiel ` kunde-a`. Daran erkennst du, dass du drin bist. Auch der Hostname in der Sandbox ist der Name.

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

Paketnamen findest du auf <https://search.nixos.org/packages>. Die Änderung greift beim nächsten `sandbox <name>`. Die Pakete kommen aus demselben nixpkgs wie das System, `update` + `rebuild` aktualisiert also auch die Sandboxen.

In der Sandbox selbst lässt sich keine Software installieren, weil es dort kein `nix` gibt. Projektabhängigkeiten wie `pip install` (in einem `.venv`) oder `npm install` lassen sich installieren und landen im Sandbox-Ordner. Sie brauchen dafür aber Netzwerk. Pakete mit **vorkompilierten Binaries** funktionieren oft nicht (siehe [Grenzen](#grenzen)).

Immer dabei: fish, bash, coreutils, findutils, grep, sed, awk, diff, less, CA-Zertifikate.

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

- **Niemals Zugangsdaten in `config.nix` schreiben.** Sie würden im Nix-Store landen, und den kann jeder Benutzer lesen.
- Wenn möglich, SSO oder kurzlebige Credentials statt dauerhafter Access Keys verwenden.

## Git und fremde Repos

Git wird für die Sandbox nicht gebraucht. Zum Klonen in der Sandbox trägst du `git` ein, für SSH-Remotes auch `openssh`. Git-Config und SSH-Keys liegen dann in `.sandbox-home/`, dein normales `~/.ssh` ist nicht sichtbar.

**Geklonte Repos mit eigenem `flake.nix`** lassen sich in der Sandbox nicht benutzen, weil es dort kein `nix` gibt. Schau in deren `flake.nix` nach, welche Pakete sie brauchen (meist unter `devShells`), und trag sie in `config.nix` ein.

Führe fremde Flakes **nicht außerhalb** der Sandbox aus, also kein `nix develop` oder `nix run` im geklonten Ordner. Dasselbe gilt für deren `.envrc` (`direnv allow`) und für Tasks oder Launch-Configs in `.vscode/` oder `.zed/`. Das alles läuft sonst mit vollem Zugriff auf deinen Rechner.

## Editoren (Zed, VS Code)

Der Editor läuft **außerhalb** der Sandbox. Dateien bearbeiten funktioniert normal. Integriertes Terminal, Language Server, Extensions und Tasks laufen aber ohne Isolation.

Damit das Terminal im Editor automatisch in die Sandbox geht, öffne den Sandbox-Ordner im Editor und lege dort an:

Zed, `.zed/settings.json`:

```json
{ "terminal": { "shell": { "program": "sandbox" } } }
```

VS Code, `.vscode/settings.json`:

```json
{
  "terminal.integrated.profiles.linux": { "sandbox": { "path": "sandbox" } },
  "terminal.integrated.defaultProfile.linux": "sandbox",
  "terminal.integrated.automationProfile.linux": { "path": "sandbox" }
}
```

`sandbox` ohne Argument öffnet die Sandbox des Ordners, in dem das Terminal startet. Das klappt nur, wenn der Ordner unter `~/sandboxes/<name>/` liegt, sonst zeigt der Befehl nur die Hilfe an.

Autovervollständigung funktioniert meist trotzdem, weil die Pakete im `/nix/store` auch von außen sichtbar sind. Für Python zum Beispiel in der Sandbox `python -m venv .venv` ausführen und im Editor `.venv/bin/python` als Interpreter wählen.

## Grenzen

- Grafische Programme laufen in der Sandbox nicht, weil kein Wayland/X11 freigegeben ist.
- **Vorkompilierte Binaries laufen oft nicht.** Viele `pip`-Wheels mit C-Erweiterungen, npm-Pakete mit nativen Binaries und heruntergeladene Tools erwarten `/lib64/ld-linux…` und Bibliotheken wie `libstdc++`. Die gibt es hier nicht, wie auf NixOS generell. Die Lösung ist, das Tool selbst bzw. die fehlende Bibliothek in `config.nix` einzutragen.
- **Keine Hardware:** kein USB, keine GPU, kein Sound. Damit geht auch **kein YubiKey**, also kein SSH und keine Git-Signatur mit dem Key aus der Sandbox.
- **Kein SSH-Agent** vom Rechner. SSH-Keys für die Sandbox liegen in `.sandbox-home/.ssh/`.
- Bei `allowNetwork = true` gibt es keine Netzwerk-Isolation (kein Filtern nach Domains, `localhost` ist erreichbar).
- Namespaces sind keine VM. Gegen Lücken im Kernel schützt die Sandbox nicht.

## Warum so gebaut

- **`config.nix` statt eigenem Flake pro Sandbox:** Ein Flake im Sandbox-Ordner würde bei `nix run` den ganzen Ordner in den Store kopieren, inklusive `.sandbox-home/`-Credentials. Der Store ist für alle Benutzer lesbar. `sandbox` importiert nur die eine Datei `config.nix`.
- **`.sandbox/` schreibgeschützt:** Sonst könnte Code in der Sandbox seine eigene Konfiguration umschreiben, zum Beispiel Netzwerk an, und beim nächsten Start mehr Rechte bekommen.
- **`.sandbox/result`:** Das ist eine GC-Root, damit `cleanup` die Umgebung nicht löscht und der nächste Start nicht neu bauen muss.
