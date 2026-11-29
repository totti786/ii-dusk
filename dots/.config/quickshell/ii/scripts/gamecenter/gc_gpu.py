"""Which graphics card a game renders on.

A laptop with two cards draws on the integrated one unless a program is told otherwise, so
games get the dedicated card's variables whenever there is one. Detection reads sysfs only
(shared with the performance overlay), which leaves a sleeping card asleep.
"""
import os
import sys

sys.path.append(os.path.join(os.path.dirname(os.path.abspath(__file__)), os.pardir, "perfOverlay"))
import perf_monitor as PM  # noqa: E402

VENDOR_RANK = {"nvidia": 3, "amd": 2, "intel": 1}


def cards():
    """[{id, name, vendor, driver, discrete}] for the cards a game can use, the strongest first."""
    found = [g for g in PM.find_gpus() if g.driver and g.driver != "vfio-pci"]
    # An Intel card on the i915 driver is not recognised as dedicated: with nothing else
    # marked, take the one the firmware did not boot on
    none_marked = len(found) > 1 and not any(g.discrete for g in found)
    for g in found:
        g.discrete = g.discrete or (none_marked and not g.boot_vga)
    found.sort(key=lambda g: (g.discrete, VENDOR_RANK.get(g.vendor, 0), g.vram_total), reverse=True)
    return [{"id": g.slot, "name": g.short_name, "vendor": g.vendor, "driver": g.driver, "discrete": g.discrete}
            for g in found]


def env_for(choice, gpus):
    """The variables that put a game on a card. `choice` is "auto" (the dedicated one),
    "integrated" or a card's PCI id; a card that is gone counts as "auto". Nothing is needed
    with fewer than two cards."""
    if len(gpus) < 2:
        return {}
    if choice == "integrated":
        target = next((g for g in gpus if not g["discrete"]), None)
    else:
        target = next((g for g in gpus if g["id"] == choice),
                      next((g for g in gpus if g["discrete"]), None))
    if not target:
        return {}
    if target["driver"] == "nvidia":
        # What prime-run sets
        return {"__NV_PRIME_RENDER_OFFLOAD": "1", "__VK_LAYER_NV_optimus": "NVIDIA_only",
                "__GLX_VENDOR_LIBRARY_NAME": "nvidia"}
    env = {"DRI_PRIME": "pci-" + target["id"].replace(":", "_").replace(".", "_")}
    if any(g["driver"] == "nvidia" for g in gpus):
        env.update(__VK_LAYER_NV_optimus="non_NVIDIA_only", __GLX_VENDOR_LIBRARY_NAME="mesa")
    return env
