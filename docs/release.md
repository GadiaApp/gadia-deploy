# Publier une version

Une version part d'une étiquette Git. Le workflow `release.yml` construit, essaie, signe, puis prépare un **brouillon**. Aucune école ne voit la version avant la publication de ce brouillon.

## Faire une version

1. Par une PR, mettre la version dans `versions.json` et dans `appVersion` de `helm/gadia/Chart.yaml`. Vérifier les commits `api` et `frontend`, et `from` : la plus ancienne version qui peut passer directement à celle-ci.
2. Fusionner, attendre que la CI de `main` soit verte, puis :

```bash
git switch main && git pull
git tag -m "Gadia 0.2.0" v0.2.0 && git push origin v0.2.0
```

3. Attendre le workflow « Release ». S'il échoue pour une raison passagère, relancer les jobs en échec. S'il faut changer du code, faire une nouvelle version : une étiquette ne se déplace pas.
4. Relire le brouillon, écrire en français ce qui change pour les écoles, puis le publier. Les noms `stable` et `0.2` sont alors déplacés, et `gadia update` propose la version.
5. Par une PR, passer à la version suivante : `0.3.0-dev`.

Un seul brouillon à la fois : la liste des versions repart de la dernière version publiée.

**Version d'essai** : `0.2.0-rc.1`. Elle suit le même chemin, mais n'est jamais proposée aux écoles. Elle s'installe avec `gadia update --candidate`, une fois publiée, ou avec `--image ghcr.io/gadiaapp/gadia:0.2.0-rc.1`. Pour un écran Raspberry Pi : `gadia-display install … --candidate`.

**Toute première publication** : si le workflow dit qu'un paquet est privé, le rendre public dans les réglages de l'organisation (Packages), puis relancer les jobs en échec. Cela arrive deux fois : pour l'image, puis pour le chart.

## Imposer une étape

`from` décide du chemin. Si la version 0.3.0 a `"from": "0.2.0"`, un serveur en 0.1.0 installe d'abord la 0.2.0, puis la 0.3.0. `"0.0.0"` accepte toutes les versions.

## Retirer une version défectueuse

Le plus sûr est de **publier vite une version corrigée** : les serveurs déjà à jour en ont besoin. En attendant, pour ne plus la proposer :

1. Sur GitHub, modifier la publication et cocher « Set as a pre-release ». La précédente redevient la dernière, avec sa propre liste.
2. Redonner les noms `stable` et `0.2` à la précédente. Il faut un jeton GitHub avec le droit `write:packages` :

```bash
docker login ghcr.io
docker buildx imagetools create --tag ghcr.io/gadiaapp/gadia:stable --tag ghcr.io/gadiaapp/gadia:0.2 ghcr.io/gadiaapp/gadia:0.2.0
docker logout ghcr.io
```

Ne jamais supprimer l'image : les serveurs qui l'utilisent, et leurs sauvegardes, en ont besoin.

## Failles connues

Le workflow « Scan » examine la version `stable` chaque lundi et échoue si une faille critique a un correctif. Faire alors une nouvelle version, ou écrire l'exception et sa raison dans `.grype.yaml`. GitHub l'arrête après 60 jours sans activité dans le dépôt : vérifier dans l'onglet Actions qu'il est toujours actif.

Dependabot propose les mises à jour des images de base et des actions. Il ne voit pas les outils nommés dans `cli/`, `scripts/` et `helm/gadia/values.yaml` (restic, cosign, syft, grype) : les vérifier à chaque version. Ses commits ont un trailer, à retirer au moment de la fusion.
