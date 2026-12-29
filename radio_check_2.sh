#!/bin/bash

# radio_check_2.sh - v2 of radio_check.sh
# Kontroluje, jestli rádia uložená v záložkách radiotray-ng jsou stále online.
#
# v2 changes:
# - stations are checked in parallel (default 8 at a time) instead of sequentially
# - every ffprobe call is limited by a timeout, so dead streams cannot block
# - lighter ffprobe invocation: only looks for an audio stream and probes less data
# - bookmarks are parsed with a single jq call (no cat | jq | jq | sed chain)
# - all variables are quoted, printf is used instead of echo -e
# - -h exits with code 0, -t help text matches the real default
# - requires bash 4.3+ (wait -n), ffprobe and jq; mpv is only needed for -p
#
# Note: -p (playing stations with mpv) disables parallel checking, because
# several streams cannot be played at once. Use -c for the fastest check.

# Uživatelská nastavení
interactive=yes
mpv_play=no
mpv_wait=10 # jak dlouho bude mpv čekat - normálně 10 sekund
probe_timeout=10 # maximální počet sekund, které smí ffprobe strávit jednou stanicí
max_parallel=8 # kolik stanic se má kontrolovat současně

path_to_config=$HOME/.config/radiotray-ng
currentdatetime=$(date '+%Y-%m-%d_%Hh-%Mm-%Ss') # uložíme dnešní datum a čas spuštění
path_to_file=$path_to_config/stations_FAIL_$currentdatetime.txt
path_to_bookmarks=$path_to_config/bookmarks.json # cesta k záložkám radiotray-ng

# nápověda
function Help {
  echo "'radio_check_2.sh' MAN PAGE"
  echo
  echo "This script checks urls saved in radiotray-ng bookmarks using ffprobe."
  echo "Stations are checked in parallel ($max_parallel at a time, each probe limited to $probe_timeout seconds)."
  echo "With -p, stations are checked one by one and online ones play with mpv."
  echo
  echo "Failed stations are saved to $path_to_config"
  echo
  echo "Usage: radio_check_2.sh [options] (Interactive mode by default!)"
  echo "-c              Check the radios (non-interactive)."
  echo "-p              Play the radios while checking (disables parallel checking)."
  echo "-t seconds      Let mpv stay for specified number of seconds (default=$mpv_wait). Useful for slow connections, or with -p."
  echo "-h              Display this help."
}

# přepínače
while getopts "cpht:" opt; do
  case "${opt}" in
    c)  interactive=no ;;
    p)  mpv_play=yes
        echo "If the stream is up, the station will play for ${mpv_wait} seconds." ;;
    h)  Help; exit 0 ;;
    t)  if [[ ${OPTARG} =~ ^[0-9]+$ ]]; then
          mpv_wait=${OPTARG}
          echo "mpv will wait $mpv_wait seconds."
        else
          echo "Input is not a number." >&2
          exit 1
        fi ;;
    *)  echo "Error in command line parsing." >&2
        exit 1 ;;
  esac
done

# Returns 0 if the url provides an audio stream within probe_timeout seconds.
function is_online {
  timeout "$probe_timeout" ffprobe -v error -show_entries stream=codec_type \
    -select_streams a -of csv=p=0 -probesize 32k -analyzeduration 2000000 \
    -i "$1" 2>/dev/null | grep -q audio
}

# Worker for the parallel check; runs in a background subshell.
# Writes one result line (status, name, url) to its own file.
function check_station {
  local name="$1" url="$2" outfile="$3"
  if is_online "$url"; then
    printf 'OK\t%s\t%s\n' "$name" "$url" > "$outfile"
  else
    printf 'FAIL\t%s\t%s\n' "$name" "$url" > "$outfile"
  fi
}

# Paralelní kontrola: každá stanice běží na pozadí (nejvýše $max_parallel
# najednou) a výsledek si uloží do vlastního souboru. Hlavní shell
# výsledky sečte až po dokončení všech úloh.
function CheckRadiosParallel {
  local tmpdir index i name url status online failed
  tmpdir=$(mktemp -d)
  index=0
  while IFS='|' read -r name url; do
    check_station "$name" "$url" "$tmpdir/$index" &
    ((index++))
    if (( index >= max_parallel )); then
      wait -n
    fi
  done < <(jq -r '.[].stations[] | "\(.name)|\(.url)"' "$path_to_bookmarks")
  wait

  online=0
  failed=0
  for (( i=0; i<index; i++ )); do
    IFS=$'\t' read -r status name url < "$tmpdir/$i"
    if [[ $status == OK ]]; then
      ((online++))
    else
      ((failed++))
      printf '%s\n%s\n\n' "$name" "$url" >> "$path_to_file"
      echo "FAIL: $name"
    fi
  done
  rm -rf "$tmpdir"
  echo "done: $online online, $failed failed."
  if (( failed > 0 )); then
    echo "Failures saved to $path_to_file"
  fi
}

# Sekvenční kontrola použitá s -p, aby stanice hrály jedna po druhé.
# Process substitution (< <(...)) drží cyklus v aktuálním shellu.
function CheckRadiosSequential {
  local name url
  while IFS='|' read -r name url; do
    echo "checking:"
    echo "$name"
    echo "$url"
    if is_online "$url"; then
      echo "$name is still online."
      timeout "$mpv_wait" mpv "$url"
    else
      echo "$name is no longer online."
      printf '%s\n%s\n\n' "$name" "$url" >> "$path_to_file"
    fi
  done < <(jq -r '.[].stations[] | "\(.name)|\(.url)"' "$path_to_bookmarks")
  echo "done"
}

function CheckRadios {
  if [[ $mpv_play == yes ]]; then
    CheckRadiosSequential
  else
    CheckRadiosParallel
  fi
}

# interaktivní část
if [[ $interactive == yes ]]; then
  read -p "Do you want to run this script now? (y/n/h): " answer
  case $answer in
    [Yy] ) CheckRadios && exit 0 ;;
    [Nn] ) echo "Exiting…" && exit 0 ;;
    [Hh] ) Help && exit 0 ;;
    * ) echo "-> Please answer yes or no (y/n), or see help (h)." && exit 1;;
  esac
fi

CheckRadios
exit 0
