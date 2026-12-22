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

Lancer `migrate` avant `web` et `worker`, à chaque installation et à chaque mise à jour : ils refusent de démarrer sur une base qui n'est pas à jour.

L'image fonctionne sans privilège et en lecture seule. Elle écrit seulement dans `/data`, où se trouvent les fichiers de l'établissement, et dans `/tmp`.

### Réglages obligatoires

`APP_URL`, `APP_KEY`, `MFA_KEY_BASE64`, `JWT_PRIVATE_KEY_BASE64`, `JWT_PUBLIC_KEY_BASE64`, `DB_HOST`, `DB_USER`, `DB_PASSWORD`, `DB_DATABASE`.

Tous les réglages sont décrits dans le [`.env.example` de l'API](https://github.com/GadiaApp/gadia-api/blob/main/.env.example).

## Construire et essayer

Il faut Docker avec Buildx.

```bash
scripts/build.sh           # depuis les commits de versions.json
scripts/build.sh --local   # depuis ../gadia-api et ../gadia
tests/image.sh             # essaie l'image gadia:dev
```

`versions.json` fixe la version de Gadia et les commits exacts qui la composent.
