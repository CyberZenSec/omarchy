echo "Set session priority on installed speaker tuning"

config_home="${XDG_CONFIG_HOME:-$HOME/.config}"
fragment="$config_home/pipewire/omarchy-speaker-tuning.conf.d/90-tuning.conf"

if [[ ! -f $fragment || -L $fragment ]] || grep -q 'priority\.session' "$fragment"; then
  exit 0
fi

# Skip if the user removed the required limiter plugin.
omarchy-pkg-present lsp-plugins-lv2 || exit 0

selected=$(omarchy-audio-tuning match 2>/dev/null || true)
[[ -n $selected ]] || exit 0

# Skip if the user removed the laptop's audio support package so a missing
# speaker sink can never hold back later migrations.
case "$(basename "$selected")" in
  asus-zenbook-14-ux3480qa) omarchy-pkg-present asus-zenbook-14-ux3480qa-audio || exit 0 ;;
  asus-zenbook-a16-ux3607oa) omarchy-pkg-present asus-zenbook-a16-audio || exit 0 ;;
esac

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

# Skip if the user disabled the speaker-tuning service.
systemctl --user is-enabled --quiet omarchy-speaker-tuning.service 2>/dev/null || exit 0

if ! pactl list sinks short 2>/dev/null | awk -v sink="$speaker_sink" '$2 == sink { found = 1 } END { exit !found }'; then
  # If the underlying ALSA card is still present, WirePlumber only dropped the
  # speaker profile temporarily: wait for the next login without raising a
  # silent tuning sink above HDMI. If the card itself is gone (e.g. disabled in
  # BIOS), skip cleanly so later migrations are not blocked.
  if [[ $speaker_sink == alsa_output.*.* ]]; then
    speaker_card="alsa_card.${speaker_sink#alsa_output.}"
    speaker_card="${speaker_card%.*}"
    profile_state="${WIREPLUMBER_STATE_DIR:-${XDG_STATE_HOME:-$HOME/.local/state}/wireplumber}/default-profile"
    saved_profile=""
    if [[ -r $profile_state ]]; then
      saved_profile=$(awk -F= -v card="$speaker_card" '$1 == card { val = substr($0, index($0, "=") + 1) } END { print val }' "$profile_state")
    fi
    if [[ -n $saved_profile && $saved_profile != HiFi* && $saved_profile != *analog-stereo* ]]; then
      exit 0
    fi
    if pactl list cards short 2>/dev/null | awk -v card="$speaker_card" '$2 == card { found = 1 } END { exit !found }'; then
      echo "Waiting for speaker sink to reappear before updating speaker tuning priority"
      exit 75
    fi
  fi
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
elif [[ $speaker_sink == *.analog-stereo ]]; then
  tuning_priority=1010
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
