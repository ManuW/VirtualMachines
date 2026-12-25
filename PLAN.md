# Plan: App "Virtual Machines"

## 1. Ziel & Scope

Native macOS-App (SwiftUI, macOS 27.2, Virtualization Framework) zur Verwaltung von Linux-VMs (headless und mit GUI).

**MVP:**
- VMs anlegen (Wizard), verwalten, starten/pausieren/fortsetzen/stoppen (inkl. Force-Stop), löschen
- System-Installation über eine ISO, danach ISO wieder auswerfen
- Ablage unter `~/Library/Application Support/VirtualMachines/`
- Einstellungen: CPU-Kerne, RAM, Disk, Netzwerk (NAT **und Bridged**), Audio, Grafik, Konsole, serielle Ports, USB, Keyboard/Pointing
- Optional einfach machbar: Shared Directories, Sockets
- Einstellungen später bearbeiten (im gestoppten Zustand)

**Bewusst nicht im Scope:**
- macOS-Gäste, Windows, Snapshots/Cloning, iCloud-Sync
- Direct Kernel Boot (Kernel/Initrd/Cmdline) – nur als spätere optionale Erweiterung
- App-Store-Vertrieb

## 2. Festgelegte Entscheidungen

- **Installation per ISO:** EFI-Boot (`VZEFIBootLoader` + `VZEFIVariableStore`), ISO read-only eingehängt; nach Installation in den Einstellungen auswerfen (nur im gestoppten Zustand). Danach bootet EFI von `disk.img`.
- **Sandbox: aus.** Ablage im echten `~/Library/Application Support/VirtualMachines/` (kein Container-Pfad). Keine Security-Scoped Bookmarks; ISO- und Shared-Directory-Pfade werden direkt in `vm.json` gespeichert. Hardened Runtime bleibt aktiv.
- **Netzwerk Bridging ist Pflicht:** NAT (Default) + Bridged (Host-Interface-Auswahl). Benötigt Entitlement `com.apple.vm.networking` (eingeschränktes Entitlement – in M0 prüfen).
- **Sprache:** UI, Code-Kommentare, Fehlermeldungen und Bezeichner komplett Englisch.

## 3. Wichtige Rahmenbedingungen

- Entitlements: `com.apple.security.virtualization`, `com.apple.vm.networking`; bei Audio-Input zusätzlich `com.apple.security.device.audio-input` + `NSMicrophoneUsageDescription`.
- Gast-Architektur: Host ist Apple Silicon → nur arm64-Linux-Gäste (x86_64-Binaries optional via Rosetta-Directory-Share).
- Disk: Nur RAW-Images unterstützt. Leere Disk = sparse File via `truncate`/`ftruncate`, Größe muss ein Vielfaches von 512 Bytes sein. Kein qcow2.
- Laufzeitänderungen: CPU/RAM/Geräte/Medien nur im gestoppten Zustand änderbar (Konfiguration wird beim Start kopiert). Disk nur offline vergrößern (Gast muss Partition/FS erweitern), verkleinern nicht möglich.
- EFI-Boot-Einträge bleiben im Variable Store (`efi-vars.bin`) erhalten; nach Entfernen der ISO bootet die VM von der Disk.
- EFI Secure Boot (macOS-27-APIs) zunächst aus (Linux-ISOs meist nicht passend signiert).

## 4. Datenmodell & Speicherung

```
~/Library/Application Support/VirtualMachines/
  <UUID>/
    vm.json            // schemaVersion, name, cpuCount, memoryBytes, diskSizeBytes,
                       // network { mode: nat|bridged, interfaceIdentifier, macAddress },
                       // media [{ path, kind: iso, readOnly }], graphics, audio,
                       // console, serial, usb, shares, sockets, input,
                       // machineIdentifier (base64), timestamps
    disk.img           // sparse RAW
    efi-vars.bin       // EFI variable store
    console.log        // serial output
    state.vzsave       // optional: gespeicherter VM-Zustand
```

- `VMConfiguration` (Codable, versioniert) enthält alle persistierten Einstellungen.
- `VMInstance` (`@Observable`) als Runtime-Wrapper: Status, `VZVirtualMachine`, letzter Fehler.
- `VZConfigurationBuilder`: Mapping `VMConfiguration → VZVirtualMachineConfiguration` inkl. `validate()` und Min/Max-Grenzen (CPU/RAM).
- `VMStore`: atomare JSON-Writes, Ordner-Operationen, Disk-/EFI-Erzeugung; schwere Datei-IO nicht auf dem Main Thread.
- Beim Start Existenz der referenzierten Dateien prüfen; bei fehlenden Dateien (ISO/Shared Dirs) Hinweis mit "Locate…"-Option.

## 5. Feature-Matrix

| Feature | Virtualization API | Umsetzung / Einschränkung | Prio |
|---|---|---|---|
| Boot | `VZEFIBootLoader` + `VZEFIVariableStore`, `VZGenericPlatformConfiguration` + persistente `VZGenericMachineIdentifier` | Immer EFI; Installations-ISO read-only als zusätzliches Block-Device (`VZVirtioBlockDeviceConfiguration`); Fallback bei Bedarf: USB-Mass-Storage hinter XHCI (`VZUSBMassStorageDeviceConfiguration` + `VZXHCIControllerConfiguration`) | MVP |
| CPU / RAM | `CPUCount`, `memorySize` | Stepper/Slider, Grenzen aus `minimum/maximumAllowed…`; Default 4 Kerne / 4 GB | MVP |
| Disk | `VZVirtioBlockDeviceConfiguration` + `VZDiskImageStorageDeviceAttachment` | Sparse RAW `disk.img`, Größe im Wizard (Default 32 GB) | MVP |
| Medien | Storage-Attachment read-only | ISO einhängen/auswerfen (im gestoppten Zustand) | MVP |
| Netzwerk | `VZVirtioNetworkDeviceConfiguration` + `VZNATNetworkDeviceAttachment` / `VZBridgedNetworkDeviceAttachment` | NAT Default; Bridged mit Interface-Auswahl aus `VZBridgedNetworkInterface.networkInterfaces`; MAC generieren und speichern; Interface beim Start auflösen, klare Fehlermeldung wenn fehlend | MVP |
| Grafik | `VZVirtioGraphicsDeviceConfiguration` + `VZVirtioGraphicsScanoutConfiguration` | GUI an/aus, Auflösung (Default 1920×1080). Anzeige via `VZVirtualMachineView` (`NSViewRepresentable`, `capturesSystemKeys`, `automaticallyReconfiguresDisplay`) | MVP |
| Audio | `VZVirtioSoundDeviceConfiguration` + Output/Input-Stream | Output an/aus (Default an), Input optional (Mikrofon-Permission) | MVP |
| Konsole | `VZVirtioConsoleDeviceConfiguration` + `VZVirtioConsolePortConfiguration` | Interaktive Konsole im App-Fenster über Pipes/FileHandles | MVP |
| Seriell | `VZVirtioConsoleDeviceSerialPortConfiguration` + `VZFileHandleSerialPortAttachment` | Log-Datei `console.log` im VM-Ordner, Anzeige in UI | MVP |
| USB | `VZXHCIControllerConfiguration` | Controller an/aus; USB-Mass-Storage optional; Passthrough (macOS 27, `AAUSBAccessory`) → Phase 4 | MVP/opt |
| Shared Directories | `VZVirtioFileSystemDeviceConfiguration(tag:)` + `VZSingle/MultipleDirectoryShare` | Liste von Host-Ordnern, je read-only/read-write; Gast mountet `virtiofs`; Pfade direkt in `vm.json` | MVP |
| Sockets | `VZVirtioSocketDeviceConfiguration` | Toggle + Host-Helfer (`connect(toPort:)`, Listener) als Basis für Guest-Agent | MVP |
| Keyboard/Pointing | `VZUSBKeyboardConfiguration`, `VZUSBScreenCoordinatePointingDeviceConfiguration` | Automatisch bei Grafik aktiv; einzeln abschaltbar | MVP |
| Extras | Entropy, Memory Balloon | Immer aktiv (Standard) | MVP |
| Rosetta (ARM Linux) | `VZLinuxRosettaDirectoryShare` | Optionaler Toggle inkl. Install-Prompt | Phase 4 |
| Clipboard | `VZSpiceAgentPortAttachment` als Console-Port | Optional (braucht `spice-vdagent` im Gast) | Phase 4 |
| VM-State speichern | `saveMachineStateTo(url:)` / `restoreMachineStateFrom(url:)` (macOS 14+) | "Suspend to disk" über App-Neustart | Phase 4 |
| USB-Passthrough, vmnet | `VZUSBPassthroughDeviceConfiguration`, `VZVmnetNetworkDeviceAttachment` | Entitlements/Permissions klären | Phase 4 |

## 6. Runtime & Lifecycle

- `VMRuntime` (`@MainActor`) besitzt die `VZVirtualMachine` (Default-Main-Queue passt zur MainActor-Isolation der App).
- Statusmaschine für die UI: `stopped`, `starting`, `running`, `paused`, `pausing`, `resuming`, `stopping`, `error`.
- Start: Config bauen → validieren → `VZVirtualMachine(configuration:)` → async `start()`. Pause/Resume analog.
- Stop: zuerst `requestStop()` (Guest-Shutdown), bei Timeout/Fehlschlag Force-Stop `stop()`. Delegate-Callbacks (`guestDidStop`, `didStopWithError`) aktualisieren Status und zeigen Fehler.
- Beim Beenden der App mit laufenden VMs: Warnung und stoppen.
- Laufzeitstatus wird nicht persistiert (außer optionalem Saved State); Konsolen-Handles werden pro Start erzeugt und beim Stop geschlossen.
- Nach Installation: UI-Hinweis "Installation complete? Eject the ISO so the VM boots from disk."

## 7. Wizard & Bearbeiten

Schritte (gleiche Views wiederverwendet für "Edit Settings"):
1. **General & Media:** Name, Installations-ISO (Pflicht bei Neuanlage, Dateiauswahl `.iso`), Disk-Größe
2. **Hardware:** CPU, RAM, Disk-Größe
3. **Network:** An/Aus, NAT/Bridged (Interface-Auswahl), MAC
4. **Graphics & Input:** GUI an/aus, Auflösung, Keyboard/Pointing
5. **Audio:** Output/Input
6. **Console & Serial:** Konsolenport, serielles Log
7. **USB & Advanced:** XHCI-Controller, Shared Directories, Socket-Gerät
8. **Summary:** Zusammenfassung, Validierung, Erstellen

- Inline-Validierung: Name nicht leer/eindeutig, CPU/RAM in erlaubten Grenzen, Disk ≥ 1 GB und 512-Byte-aligniert, ISO vorhanden, Share-Ordner existieren, virtiofs-Tag gültig, Bridged-Interface gewählt.
- Bearbeiten nur im gestoppten Zustand (Name darf live änderbar sein); Hinweisbanner "Changes take effect on next start".
- Medien-Verwaltung: ISO nachträglich einhängen/auswerfen (nur gestoppt).
- Nach Anlegen: `vm.json`, sparse `disk.img`, EFI-Variable-Store erstellen.

## 8. UI

- Hauptfenster: `NavigationSplitView` mit VM-Liste (Status-Icon, Kontextmenü Start/Pause/Resume/Stop/Edit/Delete), Toolbar (New ⌘N, Start/Stop), Empty State.
- Detail: Kopfzeile mit Status & Eckdaten, Tabs **Overview**, **Configuration**, **Console**, **Display** (VM-View bei aktiver Grafik, sonst Hinweis).
- Delete mit Bestätigungsdialog; laufende VM vorher stoppen; Ordner komplett entfernen.
- Fehler als Alert mit Detailtext (z. B. ungültige Konfiguration, Startfehler, fehlendes Bridged-Interface).
- Gesamte UI auf Englisch.

## 9. Projektstruktur (Vorschlag)

```
VirtualMachines/
  App/VirtualMachinesApp.swift
  Models/VMConfiguration.swift, VMInstance.swift
  Services/VMStore.swift, VMLibrary.swift, VZConfigurationBuilder.swift,
           VMRuntime.swift, ConsoleSession.swift
  Views/Library/…, Views/Detail/…, Views/Wizard/…, Views/Runtime/VMDisplayView.swift
  VirtualMachines.entitlements
```

## 10. Projekt-Settings (M0)

- `ENABLE_APP_SANDBOX = NO`
- Entitlements:
  - `com.apple.security.virtualization` = true
  - `com.apple.vm.networking` = true
  - `com.apple.security.device.audio-input` = true (+ `NSMicrophoneUsageDescription`)
- Hardened Runtime bleibt aktiv
- Storage-Root: `FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)` + `/VirtualMachines`
- Kein Bookmark-Handling

## 11. Meilensteine

- **M0 – Setup & Entitlement-Check:** Sandbox deaktivieren, Entitlements inkl. `com.apple.vm.networking`, Signing testen, Bridged-Verbindung mit Mini-Test verifizieren, Ordnerstruktur anlegen, Template entfernen.
- **M1 – Core:** `VMConfiguration`, `VMStore`, sparse Disk + EFI Store, `VZConfigurationBuilder`, VM-Liste, Anlegen mit ISO, Löschen. Unit-Tests.
- **M2 – Runtime:** Start/Pause/Resume/Stop/Force-Stop, EFI-Boot von ISO, Konsole/Seriell-Log, GUI-View, Fehlerbehandlung, Quit-Handling.
- **M3 – Wizard & Bearbeiten:** Alle Schritte inkl. Bridged-Auswahl, ISO nachträglich auswerfen/einhängen, Validierung.
- **M4 – Extras:** Rosetta, Clipboard (Spice-Agent), Saved State, USB-Passthrough, ggf. vmnet-Host-Only.

## 12. Tests

- Swift Testing: Codable-Roundtrip/Migration, Store-CRUD & Pfade, sparse Disk-Größe, Config-Builder + `validate()`, Wizard-Validierungsregeln, Bridged-Interface-Auflösung.
- UI-Tests: Wizard anlegen → Liste → bearbeiten → ISO auswerfen → löschen; Button-Zustände je Status.
- Optionaler Integrationstest mit echter arm64-ISO (per Env-Var gated, nicht in Standard-CI).

## 13. Risiken

- `com.apple.vm.networking` ist ein eingeschränktes Entitlement: ggf. Beantragung bei Apple bzw. passendes Signing-Profil nötig. Wird in M0 vor allem anderen geprüft.
- EFI-Boot von ISO per virtio-block kann je nach Distro/EFI abweichen → Fallback USB-Mass-Storage hinter XHCI.
- ARM64-only: x86_64-ISOs booten auf Apple Silicon nicht.
