# gadia-deploy

Image officielle, Docker Compose, Helm et outils d'exploitation de Gadia.

> **La version 0.1.0 sert à essayer l'installation. Ne pas y mettre de vraies données d'élèves.** Les comptes et les droits seront revus avant l'ouverture aux établissements.

Pour Kubernetes, voir [`helm/README.md`](helm/README.md). Pour signaler une faille, voir [`SECURITY.md`](SECURITY.md).

## Installer sur un serveur

Il faut Debian ou Ubuntu, 2 Go de mémoire, 5 Go de disque, et Docker 28 avec Compose 2.30 ou plus. Prendre Docker dans [son dépôt officiel](https://docs.docker.com/engine/install/) : celui de la distribution est souvent trop ancien. Puis :

```bash
curl -fLO https://github.com/GadiaApp/gadia-deploy/releases/latest/download/gadia
sudo bash gadia install
```

La commande demande le domaine et le type de HTTPS :

| Choix | Quand |
|---|---|
| Automatique | Le domaine mène à ce serveur, et ses ports 80 et 443 sont ouverts sur Internet |
| Certificat fourni | L'établissement a son propre certificat |
| Proxy existant | Un autre logiciel du serveur s'occupe déjà du HTTPS |

Ensuite :

| Commande | Effet |
|---|---|
| `gadia status` | Version, adresse et état des services |
| `gadia doctor` | Cherche les problèmes et propose une correction |
| `gadia logs web` | Journaux d'un service |
| `gadia stop`, `gadia start` | Arrête et démarre, sans perdre de données |
| `gadia install` | Change le domaine, le HTTPS ou le certificat |
| `gadia update` | Installe une version plus récente |
| `gadia backup` | Sauvegarde tout de suite, sans arrêter Gadia |
| `gadia restore` | Remet en place une sauvegarde |
| `gadia reset` | Efface toutes les données et repart de zéro |
| `gadia admin` | Crée un administrateur, ou débloque son compte |
| `gadia mail` | Règle l'envoi des e-mails |
| `gadia solver` | Règle le calcul automatique de l'emploi du temps |
| `gadia weather` | Règle la météo des écrans |

### Le premier administrateur

L'installation propose de le créer. Sinon :

```bash
sudo gadia admin
```

La commande demande un prénom et un nom, puis affiche un identifiant et un code. La personne les recopie sur `https://<domaine>/activation`, choisit son mot de passe et ajoute la double authentification. **En nommer deux** : si le seul administrateur part ou perd son téléphone, il faut revenir sur ce serveur.

En cas de problème, sans passer par Gadia :

| Commande | Quand |
|---|---|
| `gadia admin --code <identifiant>` | Mot de passe perdu |
| `gadia admin --remove-second-step <identifiant>` | Téléphone et codes de secours perdus |

### Les e-mails

Ils sont facultatifs. Sans eux, un mot de passe oublié se règle avec un code imprimé par l'établissement. Avec eux, chacun peut enregistrer une adresse de récupération dans « Mon compte », et Gadia prévient quand un compte change.

```bash
sudo gadia mail
```

La commande demande le serveur d'envoi, envoie un message d'essai, et n'enregistre rien s'il échoue. `gadia mail --test <adresse>` recommence l'essai, `gadia mail --off` arrête les envois.

Pour ne pas finir dans les indésirables, trois réglages du domaine de l'expéditeur, à demander à celui qui gère les e-mails de l'établissement :

- **SPF** : la liste des serveurs qui ont le droit d'envoyer pour ce domaine.
- **DKIM** : une signature ajoutée par le serveur d'envoi.
- **DMARC** : ce que doit faire celui qui reçoit un message sans l'un ni l'autre.

### Le solveur

Il est facultatif. Sans lui, l'emploi du temps se construit à la main. Avec lui, « Construire » propose de compléter la grille, et « Aujourd'hui » de déplacer les cours d'un professeur absent. C'est un service à part, qui n'est pas dans ce dépôt : son responsable donne une adresse en `https://` et une clé.

```bash
sudo gadia solver
```

La commande essaie l'adresse et la clé, et n'enregistre rien si l'essai échoue. `gadia solver --test` recommence l'essai, `gadia solver --off` arrête de s'en servir. Seul ce serveur appelle le solveur, en sortie et en HTTPS : aucun port n'est à ouvrir. Il n'envoie ni nom, ni adresse, ni motif d'absence.

### La météo des écrans

Elle est facultative. Elle vient de Météo-France, et chaque serveur a sa propre clé, gratuite :

1. Créez un compte sur https://portail-api.meteofrance.fr.
2. Abonnez-vous à l'API « Modèle AROME » (pas AROME-PI, ni PE-AROME, ni les paquets).
3. Générez une clé API. Une durée de `94608000` secondes la fait durer 3 ans.

```bash
sudo gadia weather
```

La clé ne s'affiche pas. La commande l'essaie, et n'enregistre rien si l'essai échoue. `gadia weather --test` recommence l'essai, `gadia weather --off` arrête la météo. Dans Gadia, choisissez ensuite la commune : « Réglages », puis « Météo des écrans ».

Notez la date de fin de la clé et de l'abonnement. `gadia doctor` signale une clé qui n'est plus acceptée.

### Les transports des écrans

Rien à régler sur le serveur : l'école choisit son réseau dans « Réglages ». Le serveur lit les horaires chaque nuit sur transport.data.gouv.fr, et là où chaque réseau les publie : il doit pouvoir sortir en HTTPS vers tout Internet.

### L'ENT

Il est facultatif, et se règle dans Gadia : « Réglages », puis « Connexion ». La notice à donner à l'administrateur de l'ENT est dans `docs/notice-ent.md`.

```bash
sudo gadia sign-in          # montre comment on entre dans chaque espace
sudo gadia sign-in --test   # essaie aussi l'ENT
```

**Si l'ENT est en panne**, les personnes dont l'espace s'ouvre seulement avec lui ne peuvent plus entrer. Un administrateur peut leur ouvrir le compte Gadia dans les réglages. S'il ne le peut pas, cette commande le fait :

```bash
sudo gadia sign-in --open tous      # tous les espaces qui dépendent seulement de l'ENT
sudo gadia sign-in --open parents   # un seul
```

L'ENT reste réglé, et les espaces que l'école a fermés le restent. Ceux qui n'ont pas de mot de passe ont besoin d'un code imprimé.

**Avec un proxy existant, ses journaux ne doivent pas garder l'adresse de retour de l'ENT.** Elle contient un code qui ouvre un compte, pendant un court instant. Avec Nginx :

```nginx
location ~ ^/api/auth/providers/[^/]+/return$ {
  access_log off;
  error_log /dev/null crit;
  proxy_pass http://127.0.0.1:3333;
  proxy_set_header Host $host;
  proxy_set_header X-Forwarded-Proto https;
  proxy_set_header X-Forwarded-For $remote_addr;
}
```

Avec `--https auto` ou `files`, Gadia s'en charge.

### Les fichiers

Tout se trouve dans `/opt/gadia` :

- `gadia.env` : les réglages et les secrets. **En garder une copie en lieu sûr** : sans ce fichier, les données sont perdues. Après une modification, lancer `gadia start`.
- `backup.env` : l'accès aux sauvegardes et la clé de récupération.
- `compose.override.yml` : à créer pour adapter Compose. Gadia ne le modifie jamais.
- Les autres fichiers sont remplacés par Gadia : ne pas les modifier.

Avec un proxy existant, celui-ci doit envoyer les requêtes vers `http://127.0.0.1:3333` et indiquer l'adresse du visiteur dans l'en-tête `X-Forwarded-For`. S'il y a un second proxy devant lui, ajouter son adresse dans `gadia.env` : `TRUSTED_PROXIES=loopback,uniquelocal,192.0.2.10`. Sinon, toute l'école partage une seule limite de débit.

Ce proxy doit aussi accepter les scans des questionnaires papier, qui font jusqu'à 100 Mo, et laisser trois minutes pour les envoyer. Nginx s'arrête à 1 Mo si rien n'est réglé. Dans le bloc `server` de Gadia :

```nginx
client_max_body_size 110m;
```

Traefik coupe un envoi après 60 secondes : augmenter `respondingTimeouts.readTimeout` de son entrée HTTPS, par exemple à `180s`.

## Les écrans d'information

Pour transformer un Raspberry Pi en écran du hall ou d'un étage, voir [`display/README.md`](display/README.md).

## Sauvegarder

```bash
sudo gadia backup --to sftp:gadia@serveur:/sauvegardes
```

| Destination | Forme |
|---|---|
| Dossier, par exemple un disque externe ou un partage réseau | `/mnt/sauvegardes` |
| Stockage S3 | `s3:https://s3.exemple.fr/seau/dossier` |
| Serveur SSH (SFTP) | `sftp:utilisateur@serveur:/dossier` |

La commande crée la **clé de récupération**, l'affiche une fois et fait une première sauvegarde. Garder cette clé hors du serveur : sans elle, personne ne peut lire les sauvegardes si le serveur est perdu.

Ensuite, Gadia se sauvegarde chaque nuit, vers 3 heures, et toutes les deux heures entre 7 heures et 20 heures. Si le serveur est perdu en journée, il manque donc environ deux heures de saisie. Chaque sauvegarde est chiffrée et contient la base, les fichiers, les réglages et les secrets. Sont gardées : toutes celles des dernières 24 heures, puis une par jour pendant 7 jours, une par semaine pendant 4 semaines et une par mois pendant 12 mois. `gadia backup --list` les affiche, `gadia backup --check` les relit toutes, et `gadia doctor` prévient si elles s'arrêtent.

À savoir :

- **Choisir un autre endroit que ce serveur.** Sinon, une panne de disque emporte aussi les sauvegardes.
- **Un serveur piraté peut effacer ses propres sauvegardes.** Activer le versionnage du seau S3, ou garder une seconde copie ailleurs.
- **Fichiers dans S3** (`STORAGE_DISK=s3`) : seule la base est sauvegardée. Les fichiers doivent être protégés par le service S3. Un serveur d'essai est refusé, car il pourrait effacer ces fichiers.
- **RGPD** : une donnée effacée dans Gadia reste jusqu'à 12 mois dans les sauvegardes. L'indiquer dans le registre des traitements.
- En auto-hébergement, vérifier les sauvegardes relève de l'établissement. Essayer une restauration sur un autre serveur une fois par an.

## Mettre à jour

```bash
sudo gadia update
```

Gadia télécharge la nouvelle version et fait une sauvegarde sans s'arrêter. La coupure, d'une dizaine de secondes sur une petite base, sert à copier la base, l'adapter et redémarrer. Les visiteurs voient une page d'attente.

**Si la nouvelle version ne fonctionne pas, l'ancienne revient seule, avec ses données.** Après une coupure de courant, `gadia start` termine la mise à jour ou l'annule ; `gadia update --cancel` revient à l'ancienne version.

- Personne n'est déconnecté.
- Il faut assez de place libre pour une copie de la base, plus 1 Go.
- Certaines versions sont des étapes obligatoires : Gadia les installe l'une après l'autre.
- Pour revenir plus tard à une version plus ancienne, reprendre une sauvegarde faite avec elle : `gadia restore`.
- `--image` choisit une image précise.
- `--candidate` installe la dernière version d'essai (`0.2.0-rc.1`), **jamais avec de vraies données**. Sans cette option, Gadia ne la propose pas. Le serveur doit joindre `api.github.com`.
- `gadia status` et `gadia doctor` cherchent la dernière version sur GitHub, sans rien envoyer sur l'établissement. Pour l'éviter, ajouter `GADIA_UPDATE_CHECK=off` dans `gadia.env`.
- Avec un proxy existant, c'est lui qui répond pendant la coupure : y prévoir une page pour les erreurs 502 et 503.

## Vérifier l'origine de Gadia

`gadia install`, `update` et `restore` contrôlent la signature de l'image avant de l'utiliser. Une signature absente ou fausse est toujours refusée : ne pas utiliser cette image.

Si un pare-feu filtre les sorties, ouvrir le port 443 vers :

| Adresse | Pour |
|---|---|
| `ghcr.io`, `pkg-containers.githubusercontent.com` | Image de Gadia et outil de contrôle |
| `tuf-repo-cdn.sigstore.dev` | Contrôle de la signature |
| `github.com`, `release-assets.githubusercontent.com` | Commande et liste des versions |
| `registry-1.docker.io`, `auth.docker.io`, `production.cloudfront.docker.com`, `production.cloudflare.docker.com` | PostgreSQL, Caddy et restic |
| `acme-v02.api.letsencrypt.org`, `acme.zerossl.com` | Certificat automatique |

Si le contrôle est impossible, `--skip-signature` s'en passe. Démarrer et utiliser Gadia ne demande aucun de ces accès.

Pour vérifier la commande elle-même avant de la lancer, avec [cosign](https://docs.sigstore.dev/cosign/system_config/installation/) :

```bash
version=0.1.0
curl -fLO https://github.com/GadiaApp/gadia-deploy/releases/download/v$version/gadia
curl -fLO https://github.com/GadiaApp/gadia-deploy/releases/download/v$version/gadia.sigstore.json
cosign verify-blob --bundle gadia.sigstore.json \
  --certificate-identity "https://github.com/GadiaApp/gadia-deploy/.github/workflows/release.yml@refs/tags/v$version" \
  --certificate-oidc-issuer https://token.actions.githubusercontent.com gadia
```

Chaque publication contient aussi la liste des composants de l'image (`gadia-amd64.spdx.json` et `gadia-arm64.spdx.json`), signée de la même façon. L'image indique les commits exacts de ses sources : `docker image inspect`.

## Restaurer

Sur un serveur neuf, avec Docker :

```bash
curl -fLO https://github.com/GadiaApp/gadia-deploy/releases/latest/download/gadia
sudo bash gadia restore --from sftp:gadia@serveur:/sauvegardes
```

La commande demande la clé de récupération et la sauvegarde à reprendre. Elle remet la version de Gadia utilisée lors de cette sauvegarde ; `gadia update` installe ensuite la plus récente. Elle demande aussi si ce serveur remplace l'ancien :

- **oui** : il continue les sauvegardes au même endroit. L'ancien serveur ne doit plus servir : ses sauvegardes sont refusées.
- **non** : c'est un essai, il n'écrit rien dans les sauvegardes.

Sur un serveur où Gadia fonctionne déjà, `sudo gadia restore` remplace ses données, après confirmation. Gadia reste disponible pendant le chargement et s'arrête seulement à la fin. En cas d'échec, les données précédentes reviennent. Après une coupure de courant, `gadia start` termine ou annule la restauration ; `gadia restore --cancel` revient aux données précédentes.

Après une restauration, tout le monde doit se reconnecter, et les liens envoyés par e-mail ne marchent plus. Les codes imprimés qui n'avaient pas servi au moment de la sauvegarde restent valables.

Tout ce qui a changé depuis la sauvegarde est perdu, y compris ce qui protège les comptes. Refaites donc ce qui a été fait entre-temps :

- un compte désactivé, un rôle retiré ou une adresse de récupération retirée reviennent ;
- une personne qui a utilisé sa feuille depuis la sauvegarde a de nouveau besoin d'elle, et le code de cette feuille marche encore. Si la feuille a pu être perdue, donnez un nouveau code : il annule l'ancien.

Sans question (`--yes`), la clé est lue dans la variable `RESTIC_PASSWORD`.

## Repartir de zéro

```bash
sudo gadia reset
```

La commande efface tout ce que contient Gadia, comme après une nouvelle installation : années scolaires, élèves, personnel, emplois du temps, absences, fichiers, écrans, réglages de l'établissement et tous les comptes, même ceux des administrateurs. Il faut taper le domaine pour confirmer. Elle garde les réglages du serveur : adresse, certificat, e-mails, solveur et sauvegardes. Elle propose ensuite de créer le premier administrateur.

- Elle fait d'abord une sauvegarde. Si cette sauvegarde échoue, rien n'est effacé. `--skip-backup` s'en passe : **les données sont alors perdues**, sauf dans les sauvegardes déjà faites.
- Si Gadia ne redémarre pas, les données précédentes reviennent. Après une coupure de courant, `gadia start` termine ou annule ; `gadia restore --cancel` revient aux données précédentes tant que ce n'est pas terminé.
- **Les anciennes données restent dans les sauvegardes**, jusqu'à un an. `gadia restore` les reprend.
- Avec un stockage S3, les fichiers restent dans le seau : les y effacer soi-même.

## L'image

Une seule image contient l'API et le front. Le mot donné au lancement choisit son rôle :

| Mot | Rôle |
|---|---|
| `web` (par défaut) | Sert l'application et l'API sur le port 3333 |
| `worker` | Exécute les tâches de fond et les tâches planifiées |
| `migrate` | Met la base à jour, puis s'arrête |
| `keys` | Écrit les secrets d'une nouvelle instance, puis s'arrête |

Lancer `migrate` avant `web` et `worker`, à chaque installation et à chaque mise à jour : ils refusent de démarrer sur une base qui n'est pas à jour.

L'image fonctionne sans privilège et en lecture seule. Elle écrit seulement dans `/data`, où se trouvent les fichiers de l'établissement, et dans `/tmp`.

### Où sont gardés les fichiers

- **Volume Docker** (`-v gadia:/data`) : rien à préparer.
- **Dossier du serveur** (`-v /srv/gadia:/data`) : il doit appartenir à l'utilisateur 1000, avec `sudo chown 1000:1000 /srv/gadia`. Sinon, `/api/health/ready` répond 503.

### Réglages

Ces réglages sont obligatoires :

`APP_URL`, `APP_KEY`, `MFA_KEY_BASE64`, `DB_HOST`, `DB_USER`, `DB_PASSWORD`, `DB_DATABASE`.

Le [`.env.example` de l'API](https://github.com/GadiaApp/gadia-api/blob/main/.env.example) explique chaque réglage. Les clés et le mot de passe de la base se créent avec `(umask 077; docker run --rm --log-driver none ghcr.io/gadiaapp/gadia:stable keys > gadia.env)` ; ce fichier doit rester privé. **Ne pas le donner tel quel à l'image** : il est fait pour le développement. L'image fixe déjà `NODE_ENV`, `HOST`, `PORT` et `STORAGE_PATH`, à ne pas changer. Elle propose aussi `TZ=Europe/Paris`, `LOG_LEVEL=info`, `DB_PORT=5432`, `LIMITER_STORE=database` et `STORAGE_DISK=local`.

### Exemple

Avec les réglages obligatoires dans `gadia.env` et une base PostgreSQL joignable :

```bash
gadia() {
  docker run --env-file gadia.env --read-only --tmpfs /tmp --cap-drop ALL -v gadia:/data "$@"
}
gadia --rm ghcr.io/gadiaapp/gadia:0.1.0 migrate
gadia -d --name gadia-web -p 127.0.0.1:3333:3333 ghcr.io/gadiaapp/gadia:0.1.0 web
gadia -d --name gadia-worker ghcr.io/gadiaapp/gadia:0.1.0 worker
```

## Construire et essayer

Il faut Docker avec Buildx.

```bash
scripts/build.sh           # depuis les commits de versions.json
scripts/build.sh --local   # depuis ../gadia-api et ../gadia
tests/image.sh             # essaie l'image gadia:dev
tests/build.sh             # vérifie ce qui est envoyé à Docker
tests/compose.sh           # essaie Compose et chaque type de HTTPS
tests/install.sh           # essaie l'installation
tests/doctor.sh            # essaie le diagnostic
tests/admin.sh             # essaie la création des administrateurs
tests/mail.sh              # essaie le réglage des e-mails
tests/solver.sh            # essaie le réglage du solveur
tests/weather.sh           # essaie le réglage de la météo
tests/signin.sh            # essaie l'état de l'ENT et la porte de secours
tests/backup.sh            # essaie la sauvegarde
tests/destinations.sh      # essaie S3, SFTP et la clé de récupération
tests/restore.sh           # essaie la restauration
tests/restore-failures.sh  # essaie les restaurations interrompues
tests/restore-recovery.sh  # essaie les pannes pendant l'échange des données
tests/update.sh            # essaie la mise à jour
tests/update-failures.sh   # essaie les mises à jour qui échouent
tests/reset.sh             # essaie la remise à zéro
tests/versions.sh          # essaie la recherche de versions
tests/standalone.sh        # essaie la commande en un seul fichier
tests/signature.sh         # essaie le contrôle de la signature
tests/release-list.sh      # essaie la liste des versions
```

Pour installer l'image construite ici : `sudo cli/gadia install --image gadia:dev`. Les fichiers installés viennent de l'image : la reconstruire après un changement dans `cli/` ou `compose/`.

`versions.json` fixe la version de Gadia et les commits exacts qui la composent. Pour publier une version, voir [`docs/release.md`](docs/release.md).
