# shellcheck shell=bash disable=SC2016,SC2034,SC2154
# Update to another version, used by the "gadia" command. The exchange, the way
# back and the state on the disk are those of restore.sh. Here, the exchanged
# data is a copy of the one in place, which the new version then migrates.
UPDATE_DIR=$GADIA_DIR/update

version_of() { docker image inspect "$1" --format '{{index .Config.Labels "org.opencontainers.image.version"}}' 2>/dev/null; }

# is_newer <version> <other>: 0.10.0 is newer than 0.9.0, itself newer than
# 0.9.0-rc.1
is_newer() {
  docker run --rm --network none --label "$TOOL_LABEL" --entrypoint node "$(setting GADIA_IMAGE)" -e "$COMPARE_VERSIONS"'
    const [version, other] = process.argv.slice(1)
    if (!parse(version) || !parse(other)) process.exit(2)
    process.exit(compare(version, other) > 0 ? 0 : 1)' "$1" "$2"
}
COMPARE_VERSIONS='
  const parse = (version) => /^(\d+)\.(\d+)\.(\d+)(?:-([0-9A-Za-z.-]+))?$/.exec(version ?? "")
  const compare = (first, second) => {
    const [a, b] = [parse(first), parse(second)]
    for (const n of [1, 2, 3]) if (+a[n] !== +b[n]) return a[n] - b[n]
    if (!a[4] || !b[4]) return (a[4] ? 0 : 1) - (b[4] ? 0 : 1)
    const [c, d] = [a[4].split("."), b[4].split(".")]
    for (let n = 0; n < Math.max(c.length, d.length); n++) {
      if (c[n] === d[n]) continue
      if (c[n] === undefined || d[n] === undefined) return c[n] === undefined ? -1 : 1
      const numbers = [c[n], d[n]].map((part) => /^\d+$/.test(part))
      if (numbers[0] && numbers[1]) return c[n] - d[n]
      if (numbers[0] !== numbers[1]) return numbers[0] ? -1 : 1
      return c[n] < d[n] ? -1 : 1
    }
    return 0
  }
'

# find_version: reads the list of versions. Leaves in $latest the most recent
# one, empty when there is nothing newer, and in $next and $next_image the one
# to install now: a mandatory version may come before. The request only holds
# what any download does. Fails when the list cannot be used.
UPDATE_URL=https://github.com/GadiaApp/gadia-deploy/releases/latest/download/versions.json
find_version() {
  local url found image
  latest='' next='' next_image=''
  image=$(setting GADIA_IMAGE) url=$(setting GADIA_UPDATE_URL)
  # A list never makes a command wait for the download of an image
  docker image inspect "$image" >/dev/null 2>&1 || return 1
  found=$(docker run --rm --label "$TOOL_LABEL" --log-driver none --read-only --cap-drop ALL --entrypoint timeout "$image" \
    -s KILL 5 node -e "$COMPARE_VERSIONS"'
    const [url, current] = process.argv.slice(1)
    const stable = (version) => typeof version === "string" && /^\d{1,9}\.\d{1,9}\.\d{1,9}$/.test(version)
    const image = /^[a-z0-9][a-z0-9.:\/_-]*@sha256:[0-9a-f]{64}$/
    const read = async () => {
      const response = await fetch(url, { signal: AbortSignal.timeout(3000) })
      const { format, versions } = await response.json()
      if (!response.ok || format !== 1 || !Array.isArray(versions) || !parse(current)) throw new Error()
      const known = versions.filter(({ version }) => !/^\d+\.\d+\.\d+-[0-9A-Za-z.-]+$/.test(version))
      if (!known.every((entry) => stable(entry.version) && stable(entry.from) && image.test(entry.image))) throw new Error()
      const newer = known.filter(({ version }) => compare(version, current) > 0).sort((a, b) => compare(b.version, a.version))
      if (newer.length === 0) return
      const next = newer.find(({ from }) => compare(current, from) >= 0)
      console.log(newer[0].version, next?.version ?? "", next?.image ?? "")
    }
    read().then(() => process.exit(0), () => process.exit(1))
  ' "${url:-$UPDATE_URL}" "$(version_of "$image")" 2>/dev/null) || return 1
  read -r latest next next_image <<<"$found" || true
}

# find_candidate: leaves in $version the most recent published version, release candidates
# included, or nothing when none is newer. They are in no list: GitHub tells which exist.
CANDIDATES_URL=${GADIA_CANDIDATES_URL:-https://api.github.com/repos/GadiaApp/gadia-deploy/releases?per_page=100}
find_candidate() {
  version=$(docker run --rm --label "$TOOL_LABEL" --log-driver none --read-only --cap-drop ALL --entrypoint timeout "$(setting GADIA_IMAGE)" \
    -s KILL 10 node -e "$COMPARE_VERSIONS"'
    const [url, current] = process.argv.slice(1)
    const known = /^v(\d{1,9}\.\d{1,9}\.\d{1,9}(?:-rc\.\d{1,9})?)$/
    const read = async () => {
      const response = await fetch(url, { signal: AbortSignal.timeout(8000) })
      const releases = await response.json()
      if (!response.ok || !Array.isArray(releases) || !parse(current)) throw new Error()
      const versions = releases.filter((one) => one?.draft !== true).flatMap((one) => known.exec(one?.tag_name)?.[1] ?? [])
      const [newest] = versions.filter((one) => compare(one, current) > 0).sort((a, b) => compare(b, a))
      if (newest) console.log(newest)
    }
    read().then(() => process.exit(0), () => process.exit(1))
  ' "$CANDIDATES_URL" "$current" 2>/dev/null)
}

# Leaves $latest empty when the search is disabled, or fails
check_version() {
  latest=''
  [ "$(setting GADIA_UPDATE_CHECK)" != off ] || return 0
  find_version || latest=''
}

# extract_program <image> <folder>: without running anything of this image
extract_program() {
  local container code=0
  rm -rf "$2"
  mkdir -p "$2" || return 1
  container=$(docker create --label "$TOOL_LABEL" "$1") || return 1
  docker cp -q "$container:/usr/local/share/gadia/." "$2" 2>/dev/null || code=1
  docker rm -fv "$container" >/dev/null 2>&1 || true
  [ $code = 0 ] && [ -f "$2/cli/gadia" ] && [ -f "$2/compose/compose.yml" ] && [ -f "$2/compose/caddy/common.caddy" ]
}

# In the same form as the sources, for write_program
save_program() {
  local target=$GADIA_DIR/program.previous file
  rm -rf "$target" "$target.new"
  mkdir -p "$target.new/cli" "$target.new/compose/caddy" "$target.new/systemd" || return 1
  cp -p "$GADIA_DIR/bin/gadia" "$target.new/cli/" || return 1
  for file in "$GADIA_DIR"/compose*.yml; do
    # The one of the school is not ours
    [ "${file##*/}" = compose.override.yml ] || cp -p "$file" "$target.new/compose/" || return 1
  done
  cp -p "$GADIA_DIR"/caddy/* "$target.new/compose/caddy/" || return 1
  cp -p "$GADIA_DIR"/systemd/* "$target.new/systemd/" || return 1
  sync
  mv "$target.new" "$target" || return 1
  flush "$GADIA_DIR"
}

# Nothing is copied before this point: the school can still use Gadia
copy_data() {
  # Of an older update: going back must not use it
  rm -rf "$GADIA_DIR/program.previous" || return 1
  compose stop web worker || return 1
  set_step swapping || {
    warn "l'avancement de la mise à jour n'a pas pu être écrit. Le disque est peut-être plein."
    return 1
  }
  disconnect || return 1
  admin -c 'create database gadia_restored template gadia strategy file_copy' || return 1
  # Links, not copies: a file removed by the new version stays in the other folder
  if [ "$storage" != s3 ]; then
    in_volume 'rm -rf files.restored; cp -al files files.restored' || return 1
  fi
}

# Everything works: what is left is not needed to go back any more
finish_update() {
  local former
  former=$(ENV_FILE=$ENV_FILE.previous setting GADIA_IMAGE)
  # Only an image that can be downloaded again
  case "$former" in *@sha256:*) docker image rm "$former" >/dev/null 2>&1 || true ;; esac
  if [ -f /etc/systemd/system/gadia-backup.timer ] && has_systemd; then
    cp "$GADIA_DIR"/systemd/gadia-backup.* /etc/systemd/system/ && systemctl daemon-reload ||
      warn "la sauvegarde automatique n'a pas pu être mise à jour. Lancez : sudo cp $GADIA_DIR/systemd/gadia-backup.* /etc/systemd/system/ && sudo systemctl daemon-reload"
  fi
  rm -rf "$UPDATE_DIR"
}

abandon_update() {
  rm -rf "$UPDATE_DIR"
  if [ -z "$(restore_step)" ]; then
    rm -f "$ENV_FILE.restored"
  else
    warn "la mise à jour n'est pas terminée. Pour remettre Gadia en marche : gadia start"
  fi
}

confirm_update() {
  local answer
  if ! is_ready; then
    warn "Gadia ne fonctionne pas bien en ce moment. Pour trouver la cause : gadia doctor"
    [ -z "$yes" ] || die "la mise à jour n'a pas commencé. Pour la faire quand même, relancez-la sans --yes."
  fi
  [ -z "$yes" ] || return 0
  say "Gadia sera indisponible un court instant."
  ask "Passer de la version $current à la version $version ? (oui/non)" oui
  case "$(lower "$answer")" in oui | o) ;; *) die "mise à jour annulée, rien n'a changé." ;; esac
}

update() {
  local yes='' cancel='' skip_backup='' candidate='' given='' current version='' latest='' next='' next_image='' storage size restic
  image='' domain='' https='' cert='' key='' http_port='' https_port='' local_port='' restart_caddy=''
  while [ $# -gt 0 ]; do
    case "$1" in
      --yes) yes=1 ;;
      --cancel) cancel=1 ;;
      --skip-backup) skip_backup=1 ;;
      --candidate) candidate=1 ;;
      --skip-signature) skip_signature=1 ;;
      --image)
        [ $# -ge 2 ] || misuse "il manque une valeur après --image"
        given=$2
        shift
        ;;
      *) misuse "option inconnue : $1" ;;
    esac
    shift
  done
  [ -z "$candidate" ] || [ -z "$given" ] || misuse "choisissez --candidate ou --image, pas les deux"
  [ -w "$GADIA_DIR" ] || die "$GADIA_DIR n'est pas modifiable. Relancez la commande avec sudo."
  lock
  if [ -n "$cancel" ]; then
    cancel_restore
    return 0
  fi
  case "$(restore_step)" in new | lost) check_restored ;; esac
  recover
  kind=update origin='' adopt='' override=''
  on_exit abandon_update

  get_image "$(setting GADIA_IMAGE)"
  current=$(version_of "$(setting GADIA_IMAGE)")
  if [ -n "$candidate" ]; then
    find_candidate || die "la liste des versions d'essai est introuvable ou inutilisable. Vérifiez que ce serveur joint api.github.com, puis relancez."
    case "$version" in
      *-rc.*)
        warn "la version $version est une version d'essai. Ne l'utilisez pas avec de vraies données."
        given=$OFFICIAL_IMAGE:$version
        ;;
      # The final versions go through their own list, which knows the mandatory ones
      ?*) version='' candidate='' ;;
    esac
  fi
  if [ -z "$given" ] && [ -z "$candidate" ]; then
    find_version || die "la liste des versions est introuvable ou inutilisable. Vérifiez la connexion à Internet du serveur, puis relancez."
    if [ -n "$latest" ] && [ -z "$next" ]; then
      die "la version $current ne peut pas passer directement à la version $latest. Suivez les instructions de cette version."
    fi
    # Another list is a choice of the school
    if [ -n "$next_image" ] && [ -z "$(setting GADIA_UPDATE_URL)" ] && ! is_official "$next_image"; then
      die "l'image proposée n'est pas celle de Gadia : $next_image. Rien n'a changé."
    fi
    given=$next_image version=$next
  fi
  if [ -n "$given" ]; then
    say "Téléchargement de la nouvelle version…"
    get_image "$given"
    given=$image_name
    [ -z "$version" ] || [ "$version" = "$(version_of "$given")" ] ||
      die "l'image téléchargée ne correspond pas à la version $version annoncée. Rien n'a changé."
    version=$(version_of "$given")
  fi
  if [ -z "$given" ] || [ "$current" = "$version" ]; then
    say "Gadia est déjà à jour : version $current."
    return 0
  fi
  is_newer "$version" "$current" ||
    die "la version ${version:-inconnue} n'est pas plus récente que la version $current. Pour revenir en arrière, reprenez une sauvegarde faite avec elle : gadia restore --image $given"
  extract_program "$given" "$UPDATE_DIR" || die "l'image $given ne contient pas les fichiers de Gadia."
  [ "$(GADIA_DIR=$UPDATE_DIR/compose postgres_version)" = "$(postgres_version)" ] ||
    die "cette version utilise un autre PostgreSQL. Suivez les instructions de cette version."
  confirm_update

  say "Téléchargement des composants manquants…"
  image=$given storage=$(setting STORAGE_DISK)
  domain=$(setting GADIA_DOMAIN) https=$(setting GADIA_HTTPS)
  http_port=$(setting GADIA_HTTP_PORT) https_port=$(setting GADIA_HTTPS_PORT) local_port=$(setting GADIA_LOCAL_PORT)
  write_settings "$ENV_FILE" "$ENV_FILE.restored"
  # Named by compose.yml: older versions of Compose want it even here
  : >"$UPDATE_DIR/compose/gadia.env"
  restic=$(sed -n 's/^RESTIC_IMAGE=//p' "$UPDATE_DIR/cli/backup.sh")
  GADIA_DIR=$UPDATE_DIR/compose ENV_FILE=$ENV_FILE.restored RESTIC_IMAGE=${restic:-$RESTIC_IMAGE} pull_components
  size=$(admin -Atc "select pg_database_size('gadia') / 1024") || die "la base de données ne répond pas. Lancez : gadia start"
  [ "$(free_kb "$GADIA_DIR")" -ge $((size + 1024 * 1024)) ] ||
    die "il n'y a pas assez de place sur le disque. Il faut $((size / 1024 / 1024 + 2)) Go libres."
  if has_database gadia_previous || ! in_volume '[ ! -e files.previous ]'; then
    die "des données d'une ancienne opération existent encore (base gadia_previous, dossier files.previous). Vérifiez-les, puis supprimez-les."
  fi

  if [ -n "$skip_backup" ]; then
    warn "la mise à jour se fait sans sauvegarde."
  elif [ ! -f "$BACKUP_FILE" ]; then
    warn "Gadia n'est pas sauvegardé. Pour choisir où : gadia backup --to <destination>"
  else
    # Another process, which takes the lock itself
    unlock
    "$BASH" "$GADIA_DIR/bin/gadia" backup || die "la sauvegarde a échoué, la mise à jour n'a pas commencé. Pour mettre à jour quand même : --skip-backup"
    lock
    check_restored
  fi

  say "Mise à jour vers la version ${version}…"
  forget_restored_data
  [ "$https" = proxy ] || diff -r "$UPDATE_DIR/compose/caddy" "$GADIA_DIR/caddy" >/dev/null 2>&1 || restart_caddy=1
  if ! (copy_data) || ! (swap) || ! (start); then
    case "$(restore_step)" in
      swapping | starting)
        say "La mise à jour a échoué : retour à la version $current."
        roll_back
        ;;
    esac
    (start) || die "la mise à jour a échoué, et la version $current ne redémarre pas. Les données sont celles d'avant. Pour trouver la cause : gadia doctor"
    die "la mise à jour a échoué, la cause est ci-dessus. La version $current est de nouveau en place, avec ses données."
  fi
  commit
  say "Mise à jour terminée : version $version."
  if [ -n "$latest" ] && [ "$latest" != "$version" ]; then
    # The new command knows how to go further
    unlock
    "$BASH" "$GADIA_DIR/bin/gadia" update --yes ${skip_backup:+--skip-backup} ${skip_signature:+--skip-signature}
  fi
}
