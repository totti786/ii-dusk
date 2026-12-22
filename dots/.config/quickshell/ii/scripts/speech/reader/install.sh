#!/bin/bash
# Points the user's speech-dispatcher at the shell's voices, so Orca (and spd-say, Firefox, anything on
# speech-dispatcher) speaks through Kokoro/Phonon. Only writes under ~/.config/speech-dispatcher.
set -e
here="$(cd "$(dirname "$0")" && pwd)"
dir="$HOME/.config/speech-dispatcher"
mkdir -p "$dir/modules"
cat > "$dir/modules/ii.conf" <<CONF
Debug 0
GenericExecuteSynth "printf %s '\$DATA' | python3 -I '$here/spd_say.py' \$RATE"
GenericCmdDependency "python3"
GenericSoundIconFolder "/usr/share/sounds/sound-icons/"
GenericLanguage "en" "en" "utf-8"
GenericLanguage "ar" "ar" "utf-8"
GenericRateAdd 0
GenericRateMultiply 1
GenericPunctNone "none"
GenericPunctSome "some"
GenericPunctMost "most"
GenericPunctAll "all"
AddVoice "en" "MALE1" "default"
AddVoice "ar" "MALE1" "default"
DefaultVoice "default"
CONF
cat > "$dir/speechd.conf" <<CONF
# Written by scripts/speech/reader/install.sh. Every utterance goes to the shell's TextToSpeech voices.
AddModule "ii" "sd_generic" "ii.conf"
DefaultModule "ii"
DefaultLanguage "en"
CONF
systemctl --user restart speech-dispatcher.service 2>/dev/null || pkill -x speech-dispatcher 2>/dev/null || true
echo "speech-dispatcher now uses the shell's voices."
