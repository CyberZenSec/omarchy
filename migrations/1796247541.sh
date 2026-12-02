echo "Set session priority on installed speaker tuning"

config_home="${XDG_CONFIG_HOME:-$HOME/.config}"
fragment="$config_home/pipewire/omarchy-speaker-tuning.conf.d/90-tuning.conf"

if [[ ! -f $fragment || -L $fragment ]] || grep -q 'priority\.session' "$fragment"; then
  exit 0
fi

selected=$(omarchy-audio-tuning match 2>/dev/null || true)
[[ -n $selected ]] || exit 0

if [[ ! -r $selected/filter-chain.conf ]] || ! grep -q '@TUNING_PRIORITY@' "$selected/filter-chain.conf"; then
  echo "Waiting for omarchy-settings to ship updated speaker tuning priority"
  exit 75
fi

# Only refresh an unmodified copy of Omarchy's prior shipped tuning (allowing
# only the substituted target.object sink name to differ) so custom graphs are
# left untouched.
if ! cmp -s \
  <(sed -E 's|^([[:space:]]*target\.object[[:space:]]*=[[:space:]]*).*|\1"@SPEAKER_SINK@"|' "$fragment") \
  <(grep -v 'priority\.session = @TUNING_PRIORITY@' "$selected/filter-chain.conf"); then
  exit 0
fi

speaker_sink=$(awk -F'"' '/^[[:space:]]*target\.object[[:space:]]*=/ { print $2; exit }' "$fragment")
[[ -n $speaker_sink ]] || exit 0

# An update from a TTY or SSH has no audio session yet, so keep this migration
# pending for the next graphical login without failing the update.
if ! pactl info >/dev/null 2>&1; then
  echo "Waiting for an audio session to update speaker tuning"
  exit 75
fi

# If PipeWire is running without this speaker sink (for example, the user
# removed the laptop audio support package or disabled internal audio), skip
# instead of blocking later migrations.
if ! pactl list sinks short 2>/dev/null | awk -v sink="$speaker_sink" '$2 == sink { found = 1 } END { exit !found }'; then
  exit 0
fi

speaker_priority=$(LC_ALL=C pactl list sinks 2>/dev/null | awk -v sink="$speaker_sink" '
  /^Sink #/ { in_sink = 0; next }
  /^[[:space:]]*Name:[[:space:]]*/ { in_sink = ($2 == sink); next }
  in_sink && /^[[:space:]]*priority\.session = / {
    val = $0
    sub(/.*priority\.session = "/, "", val)
    sub(/".*/, "", val)
    if (val ~ /^[0-9]+$/) print val
    in_sink = 0
  }')

if [[ -n $speaker_priority ]]; then
  tuning_priority=$((speaker_priority + 1))
else
  tuning_priority=750
fi

# Update the fragment atomically and only restart a running host so active
# headphones, Bluetooth, or USB audio are never interrupted or rerouted.
rendered=$(mktemp "$fragment.XXXXXX")
trap 'rm -f "$rendered"' EXIT
sed \
  -e "s|@SPEAKER_SINK@|$speaker_sink|g" \
  -e "s|@TUNING_PRIORITY@|$tuning_priority|g" \
  "$selected/filter-chain.conf" >"$rendered"
chmod 0644 "$rendered"
mv -f "$rendered" "$fragment"
trap - EXIT

systemctl --user try-restart omarchy-speaker-tuning.service >/dev/null 2>&1 || true
