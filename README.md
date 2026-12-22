# gadia-deploy

Image officielle, Docker Compose, Helm et outils d'exploitation de Gadia.

Seule l'image existe pour l'instant. Elle n'est pas encore publiée.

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

Le [`.env.example` de l'API](https://github.com/GadiaApp/gadia-api/blob/main/.env.example) explique chaque réglage. Les clés et le mot de passe de la base se créent avec `(umask 077; docker run --rm gadia:dev keys > gadia.env)` ; ce fichier doit rester privé. **Ne pas le donner tel quel à l'image** : il est fait pour le développement. L'image fixe déjà `NODE_ENV`, `HOST`, `PORT` et `STORAGE_PATH`, à ne pas changer. Elle propose aussi `TZ=Europe/Paris`, `LOG_LEVEL=info`, `DB_PORT=5432`, `LIMITER_STORE=database` et `STORAGE_DISK=local`.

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
```

`versions.json` fixe la version de Gadia et les commits exacts qui la composent.
