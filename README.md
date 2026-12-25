# VirtualMachines

> [!NOTE]
> **Designed & supervised by human, coded by AI.** 
> Please note: The codebase is currently under active development and has not yet undergone a full manual code review. Use at your own risk.

A native macOS app for creating and running Linux virtual machines with two engines: **Apple Virtualization** (in-process via `Virtualization.framework`) and **QEMU** (managed as a child process over QMP).

## Features

- **Two engines** — choose Apple Virtualization or QEMU when creating a VM; the engine is fixed afterwards.
- **Apple Virtualization VMs**
  - EFI boot from a Linux installer ISO, sparse disk images that grow on demand
  - Configurable CPU cores, memory, and disk size
  - Graphical display with automatic guest resolution changes (`virtio-gpu`), keyboard and pointing device
  - Audio output and microphone input, USB (XHCI), virtio console, serial log (`console.log`), virtio socket device
  - Shared host directories via VirtIOFS (read-only or read-write)
  - Networking: NAT, or Host-Only / Shared / Bridged through the [vmnetd](https://github.com/ManuW/vmnetd) daemon
- **QEMU VMs**
  - ARM64 (HVF hardware acceleration or TCG) and x86_64 (TCG emulation)
  - EDK2 UEFI for ARM64 (per-VM variable store) and optionally for x86_64, SeaBIOS otherwise
  - Qcow2 and raw disks on VirtIO, IDE, or SATA buses; create new blank disks or import VMDK, VDI, raw, qcow2, and OVA files (converted to qcow2, original left untouched)
  - CPU and memory suggestions are read from OVA/OVF descriptors
  - Snapshots (create, restore, delete) for qcow2 disks via `qemu-img`
  - Direct kernel boot with optional initrd and kernel command line
  - Graphical (QEMU Cocoa window) or headless mode with serial console in the app
  - Network adapters: VirtIO, Intel e1000, Realtek RTL8139; NAT with optional host-port forwarding to guest SSH (port 22), or [vmnetd](https://github.com/ManuW/vmnetd) networks (QEMU and Apple Virtualization guests share the same vmnet L2 segment)
  - Audio (CoreAudio), USB, virtio-rng, virtio-balloon, shared directories via VirtIO 9p, extra raw QEMU arguments
- **Runtime controls** — start, pause, resume, graceful shutdown (with a fallback timeout), and force stop; a warning is shown when quitting with running VMs.
- **In-app console** — interactive console/serial tab for every VM, plus a display tab for Apple Virtualization VMs.

## Requirements

- macOS 27.2 or later (deployment target)
- Xcode with the macOS SDK
- [QEMU](https://www.qemu.org) only if you want to run QEMU-based VMs, for example `brew install qemu`
- [vmnetd](https://github.com/ManuW/vmnetd) only for Host-Only, Shared, or Bridged networking; NAT works without it

## Building

1. Open `VM.xcworkspace` in Xcode.
2. Select the `VirtualMachines` scheme and run it (⌘R).
3. The app targets macOS 27.2 and uses automatic code signing; set your own team or signing identity if needed.

QEMU binaries are located automatically in Homebrew (`/opt/homebrew`, `/usr/local`), MacPorts (`/opt/local`), `/usr`, the app bundle, and `PATH`. You can also set a custom prefix, `bin` directory, or `qemu-system-*` binary in **Settings → QEMU Installation**.

## Networking with vmnetd

Host-Only, Shared, and Bridged network interfaces are provided by [vmnetd](https://github.com/ManuW/vmnetd), a separate daemon that exposes a `vmnet` L2 network to both QEMU and Apple Virtualization guests.

Build and start it (requires root, since it uses `vmnet.framework`):

```sh
git clone https://github.com/ManuW/vmnetd.git
cd vmnetd
swift build -c release

sudo mkdir -p /var/run/vmnetd
sudo .build/release/vmnetd --mode host-only --name hostonly --socket-group staff
```

With the default network name `hostonly`, the daemon creates:

- `/var/run/vmnetd/hostonly.sock` — data socket for QEMU
- `/var/run/vmnetd/hostonly.ctl.sock` — control socket used by Apple Virtualization (VZ) guests and `vmnetctl`

Both sockets are `root:staff` with mode `0660` when started with `--socket-group staff`, so the app and QEMU run as your normal user. Defaults for host-only are subnet `192.168.168.0/24`, gateway `192.168.168.1`, and vmnet DHCP enabled (disable with `--dhcp off`).

In the VM wizard, select **Host-Only (vmnetd)**, **Shared (vmnetd)**, or **Bridged (vmnetd)** and enter the network name (leave empty for `hostonly`). A custom control socket path can be set per interface; QEMU is pointed at the matching data socket automatically. The daemon must be running before a VM with a vmnetd interface is started. One vmnetd process manages one network; start an additional instance with a different `--name` and `--mode` for each network you need.

To run vmnetd as a launch daemon instead of in the foreground:

```sh
sudo mkdir -p /opt/vmnetd/bin /var/log/vmnetd
sudo cp .build/release/vmnetd .build/release/vmnetctl /opt/vmnetd/bin/
sudo /opt/vmnetd/bin/vmnetctl install-daemon --name hostonly --mode host-only
# remove with:
sudo /opt/vmnetd/bin/vmnetctl uninstall-daemon --name hostonly
```

`vmnetctl status`, `vmnetctl clients`, `vmnetctl neighbors`, and `vmnetctl networks` inspect the running daemon. See the [vmnetd README](https://github.com/ManuW/vmnetd) for all modes and options.

## Usage

1. Click **+** and pick an engine.
2. Follow the wizard (name, media, hardware, networking, devices) and create the VM.
3. Start the VM from the toolbar and open the **Display** or **Console** tab.
   - Apple Virtualization launches the installer ISO through EFI. Remove the ISO after installation so the VM boots from its disk.
   - For QEMU headless VMs the console tab shows serial output; guests need a serial console configured (e.g. `console=ttyS0` on x86_64 or `console=ttyAMA0` on ARM64, most BSDs use `comconsole`, cloud images are preconfigured). Otherwise use SSH.
   - Shared directories for Apple Virtualization can be mounted in the guest with `mount -t virtiofs share /mnt`; QEMU 9p shares with `mount -t 9p -o trans=virtio <name> /mnt`.

## Storage

Each VM lives in its own folder under `~/Library/Application Support/VirtualMachines/<UUID>/`:

- `vm.json` — persisted VM configuration (including engine-specific settings)
- `disk.img` — sparse disk image for Apple Virtualization VMs
- `efi-vars.bin` — EFI variable store for Apple Virtualization VMs
- `console.log` — serial log for Apple Virtualization VMs
- QEMU VMs keep their disk images (`*.qcow2`), `efi-vars.fd` (ARM64), and `qemu.log` in the same folder

## Project Structure

```
VirtualMachines/
  AppDelegate.swift            Quit handling for running VMs
  VirtualMachinesApp.swift     App entry point and Settings scene
  Models/
    VMConfiguration.swift      Shared VM configuration and device models
    QEMUConfiguration.swift    QEMU engine, architecture, and device options
  Services/
    VMStore.swift              On-disk storage layout and JSON persistence
    VMLibrary.swift            In-memory VM library, validation, lifecycle
    VMRuntime.swift            Running VMs: VZVirtualMachine or QEMU process + QMP
    VZConfigurationBuilder.swift  Maps configuration to VZVirtualMachineConfiguration
    QEMUCommandBuilder.swift   Builds the QEMU launch arguments
    QEMUInstallation.swift     Locates QEMU binaries, tools, and EDK2 firmware
    QEMUImageTools.swift       qemu-img disk creation, import, and snapshots
    QMPClient.swift            QEMU Machine Protocol client
    ConsoleSession.swift       Virtio serial and QEMU serial socket console
  Views/
    Library/                   VM list sidebar and detail view (overview/display/console)
    Wizard/                    Setup wizards for both engines
    Runtime/VMDisplayView.swift  Hosts VZVirtualMachineView
    SettingsView.swift         QEMU installation path and firmware info
    ...
VirtualMachinesTests/          Swift Testing unit and integration tests
VirtualMachinesUITests/        UI tests
```

## Tests

Run the test suite in Xcode with ⌘U or:

```sh
xcodebuild test -workspace VM.xcworkspace -scheme VirtualMachines -destination 'platform=macOS'
```

The integration test in `VMRuntimeIntegrationTests` only runs when a Linux installer ISO is available. Set `VM_TEST_ISO_PATH` to the ISO path, or place `debian-13.8.0-arm64-netinst.iso` in the repository root. QEMU tests that require a local QEMU installation are skipped when QEMU is not installed.

## License

This project is licensed under the MIT License. See [LICENSE](LICENSE) for details.

[vmnetd](https://github.com/ManuW/vmnetd) is a separate project and is licensed under the Apache License 2.0.
