# gadia-deploy

Image officielle, Docker Compose, Helm et outils d'exploitation de Gadia.

L'image n'est pas encore publiée : il faut la construire (voir plus bas). La sauvegarde et la mise à jour ne sont pas encore disponibles.

**Ne pas y mettre de vraies données pour l'instant.**

## Installer sur un serveur

Il faut Debian ou Ubuntu, Docker 28 et Compose 2.30 ou plus ([dépôt officiel de Docker](https://docs.docker.com/engine/install/)), 2 Go de mémoire et 5 Go de disque.

```bash
sudo cli/gadia install --image gadia:dev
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

Tout se trouve dans `/opt/gadia` :

- `gadia.env` : les réglages et les secrets. **En garder une copie en lieu sûr** : sans ce fichier, les données sont perdues. Après une modification, lancer `gadia start`.
- `compose.override.yml` : à créer pour adapter Compose. Gadia ne le modifie jamais.
- Les autres fichiers sont remplacés par Gadia : ne pas les modifier.

Avec un proxy existant, celui-ci doit envoyer les requêtes vers `http://127.0.0.1:3333` et indiquer l'adresse du visiteur dans l'en-tête `X-Forwarded-For`. S'il y a un second proxy devant lui, ajouter son adresse dans `gadia.env` : `TRUSTED_PROXIES=loopback,uniquelocal,192.0.2.10`. Sinon, toute l'école partage une seule limite de débit.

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

`APP_URL`, `APP_KEY`, `MFA_KEY_BASE64`, `JWT_PRIVATE_KEY_BASE64`, `JWT_PUBLIC_KEY_BASE64`, `DB_HOST`, `DB_USER`, `DB_PASSWORD`, `DB_DATABASE`.

Le [`.env.example` de l'API](https://github.com/GadiaApp/gadia-api/blob/main/.env.example) explique chaque réglage. Les clés et le mot de passe de la base se créent avec `(umask 077; docker run --rm --log-driver none gadia:dev keys > gadia.env)` ; ce fichier doit rester privé. **Ne pas le donner tel quel à l'image** : il est fait pour le développement. L'image fixe déjà `NODE_ENV`, `HOST`, `PORT` et `STORAGE_PATH`, à ne pas changer. Elle propose aussi `TZ=Europe/Paris`, `LOG_LEVEL=info`, `DB_PORT=5432`, `LIMITER_STORE=database` et `STORAGE_DISK=local`.

### Exemple

Avec les réglages obligatoires dans `gadia.env` et une base PostgreSQL joignable :

```bash
gadia() {
  docker run --env-file gadia.env --read-only --tmpfs /tmp --cap-drop ALL -v gadia:/data "$@"
}
gadia --rm gadia:dev migrate
gadia -d --name gadia-web -p 127.0.0.1:3333:3333 gadia:dev web
gadia -d --name gadia-worker gadia:dev worker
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
```

`versions.json` fixe la version de Gadia et les commits exacts qui la composent.
