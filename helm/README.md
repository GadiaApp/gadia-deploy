# Gadia sur Kubernetes

Le chart `helm/gadia` installe **une** instance, pour un établissement, dans son namespace. Il faut Kubernetes 1.32 ou plus, Helm 3 ou 4, une base PostgreSQL 18, et un Gateway ou un Ingress avec son certificat.

Le chart n'est pas encore publié : l'installer depuis ce dépôt. **Ne pas y mettre de vraies données pour l'instant.**

## Installer

1. Créer une base vide, dont l'utilisateur est propriétaire. Il n'a besoin d'aucun droit particulier.
2. Créer le `Secret` de l'application. **En garder une copie en lieu sûr** : sans lui, les données sont perdues.

```bash
kubectl create namespace lycee
(umask 077
 docker run --rm --log-driver none ghcr.io/gadiaapp/gadia:VERSION keys | grep -v '^DB_PASSWORD=' > lycee.env
 cat >> lycee.env <<END
DB_HOST=postgres.exemple.fr
DB_USER=lycee
DB_PASSWORD=...
DB_DATABASE=lycee
END
)
kubectl -n lycee create secret generic gadia --from-env-file=lycee.env
```

3. Écrire les réglages, qui ne contiennent aucun secret, puis installer :

```yaml
# lycee.yaml
domain: lycee.gadia.net
secretName: gadia
route:
  type: gateway
  # sectionName : l'écouteur HTTPS du Gateway
  gateway: { name: web, namespace: gateways, sectionName: https }
backup:
  secretName: backup
```

```bash
helm upgrade --install gadia helm/gadia -n lycee -f lycee.yaml --wait --timeout 10m
```

[`values.yaml`](gadia/values.yaml) explique chaque réglage. Un réglage inconnu ou faux est refusé avant l'envoi. Après un changement dans un `Secret` : `kubectl -n lycee rollout restart deployment gadia`.

### À savoir

- **Base de données** : la liaison est chiffrée et le certificat vérifié. Si une autorité privée l'a signé, ajouter `DB_SSL_CA_BASE64` au `Secret` (`base64 < ca.pem | tr -d '\n'`).
- **Avec CloudNativePG** : `DB_HOST` est `<cluster>-rw.<namespace>.svc`, et l'autorité est la clé `ca.crt` du `Secret` `<cluster>-ca`. Le chart n'installe pas cet opérateur.
- **HTTPS** : le Gateway ou l'Ingress s'en charge, et doit renvoyer HTTP vers HTTPS. L'en-tête HSTS est ajouté avec un Gateway ; avec un Ingress, le régler dans le contrôleur.
- **Réseau** : seul le namespace de la route atteint Gadia. Gadia n'atteint que le DNS, la base et le port 443. Pour un S3 sur un autre port : `networkPolicy.egressPorts`. Ces règles demandent un réseau de cluster qui les applique.
- **Fichiers** : `helm uninstall` garde le volume. Le supprimer efface les fichiers de l'établissement.

## Sauvegarder

Créer le `Secret` nommé par `backup.secretName`. `RESTIC_PASSWORD` est la clé de récupération : la garder aussi hors du cluster.

```bash
kubectl -n lycee create secret generic backup \
  --from-literal=RESTIC_REPOSITORY=s3:https://s3.exemple.fr/sauvegardes/lycee \
  --from-env-file=backup.env   # RESTIC_PASSWORD, AWS_ACCESS_KEY_ID, AWS_SECRET_ACCESS_KEY
```

La sauvegarde part chaque nuit à 2 h 30, au même format que `gadia backup` et avec la même durée de conservation. Un échec se voit dans l'état du `Job` : le surveiller. Tout de suite :

```bash
kubectl -n lycee create job sauvegarde-1 --from=cronjob/gadia-backup
kubectl -n lycee wait --for=condition=Complete job/sauvegarde-1 --timeout=1h
```

Avec `storage.disk=s3`, seule la base est sauvegardée : protéger les fichiers avec le service S3.

## Mettre à jour

1. Sauvegarder, et attendre la fin.
2. `helm upgrade` avec la nouvelle version, `--wait` et un délai assez long pour la migration.

L'ancienne version s'arrête entièrement avant la migration : l'instance est indisponible quelques secondes à quelques minutes.

### Revenir en arrière

**`helm rollback` seul ne suffit pas** : l'ancienne version refuse une base déjà migrée. Il faut reprendre la sauvegarde faite avant, dans une base vide :

1. Créer une nouvelle base vide, et la mettre dans le `Secret` (`DB_DATABASE`).
2. Désinstaller, puis renommer ou supprimer le volume des fichiers après vérification de la sauvegarde.
3. Installer l'ancienne version avec `--set-string restore.snapshot=<identifiant>`.

Ce qui a été saisi depuis la sauvegarde est perdu.

## Restaurer, ou venir d'un serveur Compose

1. Reprendre les secrets de la sauvegarde. Sans les mêmes, la restauration est refusée, car les données seraient illisibles :

```bash
restic dump latest --tag gadia /backup/config/gadia.env | grep -E '^(APP_KEY|MFA_KEY|JWT_)' > lycee.env
```

2. Créer une base vide, compléter `lycee.env` avec les lignes `DB_…`, et créer les deux `Secret`.
3. Installer avec `restore.snapshot=latest`, et `backup.replaces=<nom>` si cette instance remplace l'ancien serveur. Ce nom est `GADIA_SERVER` dans son fichier `backup.env`. L'ancien serveur ne peut alors plus sauvegarder au même endroit : l'arrêter.

La base et le volume doivent être vides : rien n'est jamais remplacé. Le réglage `restore.snapshot` peut ensuite être retiré.

## Revenir à un serveur Compose

Sauvegarder, puis sur le serveur : `sudo gadia restore --from s3:https://…`. Désinstaller ensuite l'instance du cluster.

## Essayer le chart

```bash
export GADIA_KUBECONFIG=$(mktemp)
tests/helm-cluster.sh start   # un cluster temporaire, dans Docker
tests/helm.sh                 # installation, mise à jour, réseau
tests/helm-backup.sh          # sauvegarde
tests/helm-move.sh            # de Compose à Kubernetes, et retour
tests/helm-cluster.sh stop
```
