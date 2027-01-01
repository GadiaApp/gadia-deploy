# Gadia sur Kubernetes

Le chart `helm/gadia` installe **une** instance, pour un établissement, dans son namespace. Il faut Kubernetes 1.32 ou plus, Helm 3 ou 4, une base PostgreSQL 18, et un Gateway ou un Ingress avec son certificat.

> **La version 0.1.0 sert à essayer l'installation. Ne pas y mettre de vraies données d'élèves.**

## Installer

1. Créer une base vide, dont l'utilisateur est propriétaire. Il n'a besoin d'aucun droit particulier.
2. Créer le `Secret` de l'application. **En garder une copie en lieu sûr** : sans lui, les données sont perdues.

```bash
kubectl create namespace lycee
(umask 077
 docker run --rm --log-driver none ghcr.io/gadiaapp/gadia:0.1.0 keys | grep -v '^DB_PASSWORD=' > lycee.env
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
domain: lycee.gadia.app
secretName: gadia
route:
  type: gateway
  # sectionName : l'écouteur HTTPS du Gateway
  gateway: { name: web, namespace: gateways, sectionName: https }
backup:
  secretName: backup
```

```bash
helm upgrade --install gadia oci://ghcr.io/gadiaapp/charts/gadia --version 0.1.0 \
  -n lycee -f lycee.yaml --wait --timeout 10m
```

[`values.yaml`](gadia/values.yaml) explique chaque réglage. Un réglage inconnu ou faux est refusé avant l'envoi. Après un changement dans un `Secret` : `kubectl -n lycee rollout restart deployment gadia`.

**Toujours donner `--version`.** Sans elle, Helm prend le chart le plus récent, même si sa version n'est pas encore annoncée.

Le chart désigne l'image exacte de sa version. Vérifier la signature du chart suffit donc pour les deux, avec [cosign](https://docs.sigstore.dev/cosign/system_config/installation/) :

```bash
cosign verify ghcr.io/gadiaapp/charts/gadia:0.1.0 \
  --certificate-identity https://github.com/GadiaApp/gadia-deploy/.github/workflows/release.yml@refs/tags/v0.1.0 \
  --certificate-oidc-issuer https://token.actions.githubusercontent.com
```

### Le premier administrateur

```bash
kubectl -n lycee exec deploy/gadia -c web -- \
  node /app/ace.js admin:create --first-name=Jade --last-name=Brun
```

La commande affiche un identifiant et un code, à recopier sur `https://<domaine>/activation`. En nommer deux. En cas de problème : `account:code <identifiant>` donne un nouveau code, `account:mfa:remove <identifiant>` retire la double authentification, et `admin:list` montre les administrateurs.

### Les e-mails

Facultatifs. Ajouter au `Secret` de l'application :

```bash
SMTP_HOST=smtp.exemple.fr
SMTP_PORT=587
# starttls, tls (port 465) ou none (sans mot de passe)
SMTP_SECURITY=starttls
SMTP_USER=...
SMTP_PASSWORD=...
MAIL_FROM=gadia@exemple.fr
```

Ouvrir aussi le port : `networkPolicy.egressPorts: [443, 587]`. Redémarrer, puis essayer :

```bash
kubectl -n lycee exec deploy/gadia -c web -- node /app/ace.js mail:check --to=moi@exemple.fr
```

### Le solveur

Facultatif : il calcule l'emploi du temps. Ajouter au `Secret` de l'application l'adresse, en `https://`, et la clé données par son responsable :

```bash
SOLVER_URL=https://solveur.exemple.fr
SOLVER_KEY=...
```

Redémarrer, puis essayer :

```bash
kubectl -n lycee exec deploy/gadia -c web -- node /app/ace.js solver:check
```

### À savoir

- **Base de données** : la liaison est chiffrée et le certificat vérifié. Si une autorité privée l'a signé, ajouter `DB_SSL_CA_BASE64` au `Secret` (`base64 < ca.pem | tr -d '\n'`).
- **Avec CloudNativePG** : `DB_HOST` est `<cluster>-rw.<namespace>.svc`, et l'autorité est la clé `ca.crt` du `Secret` `<cluster>-ca`. Le chart n'installe pas cet opérateur.
- **Journaux** : le Gateway ou l'Ingress ne doit pas garder l'adresse `/api/auth/providers/<ent>/return`. Avec un ENT, elle contient un code qui ouvre un compte. Retirer la partie après `?` de ses journaux, ou ne pas noter cette adresse.
- **HTTPS** : le Gateway ou l'Ingress s'en charge, et doit renvoyer HTTP vers HTTPS. L'en-tête HSTS est ajouté avec un Gateway ; avec un Ingress, le régler dans le contrôleur.
- **Réseau** : seul le namespace de la route atteint Gadia. Si le Gateway répond depuis un autre namespace (`envoy-gateway-system` par exemple), l'indiquer dans `networkPolicy.from`. Gadia n'atteint que le DNS, la base et le port 443. Pour un S3 sur un autre port : `networkPolicy.egressPorts`. Ces règles demandent un réseau de cluster qui les applique.
- **Scans** : un scan de questionnaires papier fait jusqu'à 100 Mo. Le Gateway ou l'Ingress doit l'accepter, et laisser trois minutes pour l'envoyer. Avec ingress-nginx, la limite est de 1 Mo par défaut : `route.ingress.annotations: { nginx.ingress.kubernetes.io/proxy-body-size: 110m }`. Le lire demande 1 Go de mémoire au `worker` : ne pas descendre en dessous dans `resources.worker`.
- **Fichiers** : `helm uninstall` garde le volume. Le supprimer efface les fichiers de l'établissement.

## Sauvegarder

Créer le `Secret` nommé par `backup.secretName`. `RESTIC_PASSWORD` est la clé de récupération : la garder aussi hors du cluster, sans elle les sauvegardes sont illisibles.

```bash
(umask 077
 cat > backup.env <<END
RESTIC_REPOSITORY=s3:https://s3.exemple.fr/sauvegardes/lycee
RESTIC_PASSWORD=$(LC_ALL=C tr -dc 'A-HJ-NP-Z2-9' </dev/urandom | head -c 32 | fold -w 4 | paste -sd - -)
AWS_ACCESS_KEY_ID=...
AWS_SECRET_ACCESS_KEY=...
END
)
kubectl -n lycee create secret generic backup --from-env-file=backup.env
```

Chaque établissement a sa propre destination, sa propre clé et, si possible, ses propres accès S3.

La sauvegarde part chaque nuit à 3 h 30, puis toutes les deux heures de 7 h 30 à 19 h 30, au même format que `gadia backup` et avec la même durée de conservation. Un échec se voit dans l'état du `Job` : le surveiller. Tout de suite :

```bash
kubectl -n lycee create job sauvegarde-1 --from=cronjob/gadia-backup
kubectl -n lycee wait --for=condition=Complete job/sauvegarde-1 --timeout=1h
```

Avec `storage.disk=s3`, seule la base est sauvegardée : protéger les fichiers avec le service S3.

## Mettre à jour

1. Sauvegarder, et attendre la fin.
2. `helm upgrade` avec la nouvelle `--version`, `--wait` et un délai assez long pour la migration.

L'ancienne version s'arrête entièrement avant la migration : l'instance est indisponible quelques secondes à quelques minutes.

### Revenir en arrière

**`helm rollback` seul ne suffit pas** : l'ancienne version refuse une base déjà migrée. Il faut reprendre la sauvegarde faite avant, dans une base vide :

1. Trouver l'identifiant de la sauvegarde : `restic snapshots --tag gadia`.
2. Désinstaller : `helm -n lycee uninstall gadia --wait`. La base et le volume restent.
3. Créer une nouvelle base vide, et une nouvelle demande de volume, par exemple `gadia-files-2`.
4. Mettre la nouvelle base dans le `Secret` (`DB_DATABASE`).
5. Installer l'ancienne `--version` avec `--set storage.existingClaim=gadia-files-2 --set-string restore.snapshot=<identifiant>`.

Supprimer l'ancienne base et l'ancien volume seulement après vérification.

Ce qui a été saisi depuis la sauvegarde est perdu.

## Restaurer, ou venir d'un serveur Compose

1. Reprendre les secrets de la sauvegarde. Sans les mêmes, la restauration est refusée, car les données seraient illisibles :

```bash
(umask 077; restic dump latest --tag gadia /backup/config/gadia.env | grep -vE '^(#|GADIA_|DB_|STORAGE_DISK=|TRUSTED_PROXIES=|$)' > lycee.env)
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
