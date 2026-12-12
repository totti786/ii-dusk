pragma Singleton
import Quickshell
import qs
import qs.services
import qs.modules.common

Singleton {
    id: root

    function closeAllWindows() {
        HyprlandData.windowList.map(w => w.pid).forEach(pid => {
            Quickshell.execDetached(["kill", pid]);
        });
    }

    // hyprshutdown asks apps to close, waits for them, exits Hyprland, then runs `then`.
    // It also closes the shell, so bring that back if the user presses Cancel.
    // While locked its window would be hidden, so that case uses the plain path.
    function endSession(then, label) {
        const plain = then || "pkill -i Hyprland";
        if (GlobalStates.screenLocked) {
            closeAllWindows();
            Quickshell.execDetached(["bash", "-c", plain]);
            return;
        }
        Quickshell.execDetached(["bash", "-c", `
            if ! command -v hyprshutdown >/dev/null; then eval "$3"; exit; fi
            hyprshutdown --no-fork -t "$2" \${1:+-p "$1"} || { eval "$3"; exit; }
            sleep 3
            hyprctl version >/dev/null 2>&1 && ! qs -c ii ipc show >/dev/null 2>&1 && qs -c ii -d
        `, "end-session", then, label, plain]);
    }

    function changePassword() {
        Quickshell.execDetached(["bash", "-c", `${Config.options.apps.changePassword}`]);
    }

    function lock() {
        GlobalStates.noteLock("session menu");
        Quickshell.execDetached(["loginctl", "lock-session"]);
        if (Config.options.lock.useHyprlock) {
            Quickshell.execDetached(["bash", "-c", "pidof hyprlock || hyprlock"]);
        } else {
            GlobalStates.screenLocked = true;
        }
    }

    function suspend() {
        Quickshell.execDetached(["bash", "-c", "systemctl suspend || loginctl suspend"]);
    }

    function logout() {
        endSession("", "Logging out...");
    }

    function launchTaskManager() {
        Quickshell.execDetached(["bash", "-c", `${Config.options.apps.taskManager}`]);
    }

    function hibernate() {
        // Fails silently when the kernel refuses (Secure Boot lockdown, no disk swap) — surface it
        Quickshell.execDetached(["bash", "-c", `err=$(systemctl hibernate 2>&1 || loginctl hibernate 2>&1) || notify-send -a Shell -i system-suspend-hibernate "Hibernate unavailable" "$err"`]);
    }

    function poweroff() {
        endSession("systemctl poweroff || loginctl poweroff", "Shutting down...");
    }

    function reboot() {
        endSession("systemctl reboot || loginctl reboot", "Restarting...");
    }

    function rebootToFirmware() {
        endSession("systemctl reboot --firmware-setup || loginctl reboot --firmware-setup", "Restarting to firmware...");
    }
}
