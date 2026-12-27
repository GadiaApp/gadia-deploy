# Un écran d'information avec un Raspberry Pi

Au démarrage, l'appareil ouvre seul la page des écrans de Gadia, en plein écran. Après une coupure de courant, il revient sans nouveau code.

> **Pas encore essayé sur un vrai appareil.** L'essai de trois jours, plus bas, reste à faire avant de l'installer dans un établissement.

## Ce qu'il faut

- un Raspberry Pi 4 ou 5, avec 2 Go de mémoire au moins, et son alimentation officielle ;
- une carte microSD de 16 Go, de bonne qualité ;
- un téléviseur ou un moniteur HDMI, réglé pour **ne pas s'éteindre seul** ;
- le réseau de l'établissement, par câble si possible. L'appareil doit joindre Gadia en HTTPS.

## Installer

1. Avec [Raspberry Pi Imager](https://www.raspberrypi.com/software/), écrire **Raspberry Pi OS Lite (64 bits)** sur la carte. Dans les réglages, choisir un nom, un mot de passe solide et le réseau.
2. Démarrer l'appareil, ouvrir une session, puis :

```bash
curl -fLO https://github.com/GadiaApp/gadia-deploy/releases/latest/download/gadia-display
sudo bash gadia-display install --url https://gadia.mon-lycee.fr
```

3. L'écran affiche un code. Dans Gadia, ouvrir **Écrans**, puis **Relier un écran**, et recopier ce code.

Pour un écran en portrait, ajouter `--rotate 90` ou `--rotate 270`, et choisir « Portrait » dans Gadia. La même commande change l'adresse ou le sens.

| Commande | Effet |
|---|---|
| `bash gadia-display status` | Dit si l'écran fonctionne |
| `bash gadia-display report` | Affiche la durée de chaque étape du démarrage |
| `sudo bash gadia-display remove` | Enlève tout, y compris le lien avec Gadia |

## Ce qui se passe quand…

| Situation | Effet |
|---|---|
| Le courant est coupé | L'appareil redémarre et reprend sa page |
| Le réseau est coupé | La page reste, avec l'heure de sa dernière mise à jour. Après 15 minutes, les cours s'effacent |
| L'appareil démarre sans réseau | « En attente du réseau », avec le nom de l'établissement |
| Le réseau marche, mais pas Gadia | « Gadia ne répond pas pour le moment » |
| L'appareil n'arrive pas à afficher | Un message court avec un numéro, puis un nouvel essai toutes les 30 secondes |
| Gadia est mis à jour | La page se recharge entre deux cours |
| Le navigateur s'arrête | Il redémarre en 5 secondes |

Le nom et le logo de l'établissement viennent de Gadia. L'appareil garde une copie du nom, pour l'afficher quand il démarre sans réseau.

Le navigateur redémarre aussi chaque nuit vers 4 h 30, et cette copie du nom est mise à jour.

Au démarrage, le logo de Gadia et une barre de chargement remplacent les textes du système.

### Si l'appareil ne démarre plus

L'installation change une ligne de `cmdline.txt`, sur la partition de démarrage. L'ancienne est gardée à côté, dans `cmdline.txt.gadia`. Mettre la carte dans un ordinateur, puis remplacer le premier fichier par le second.

Pour lire les textes du démarrage, brancher un clavier et appuyer sur Échap.

Un clavier ne permet pas de quitter l'affichage. Pour un dépannage, réinstaller avec `--allow-terminal` : Ctrl + Alt + F2 ouvre alors un terminal. Réinstaller ensuite sans cette option.

### Si l'écran montre une erreur

D'abord, débrancher puis rebrancher l'appareil. Si l'erreur revient :

| Message | Cause | Où regarder |
|---|---|---|
| Erreur 1 | Le système n'ouvre pas de session, malgré la réparation automatique | `journalctl -b -u systemd-logind -u dbus` |
| Erreur 2 | Le navigateur ou l'écran HDMI | `journalctl -u gadia-display -n 50` |

## Sécurité

- L'appareil ne garde qu'un accès à **son** écran : il n'ouvre rien d'autre dans Gadia. S'il est volé, le retirer dans **Écrans** : l'accès s'arrête aussitôt.
- Ne pas laisser de clavier branché. Une souris est ignorée. Changer le mot de passe de départ, et n'activer SSH que si besoin.
- Un écran éteint ou sans réseau ne montre pas une alerte. Il complète la sirène et ne la remplace pas.

## Essai de trois jours

À faire une fois, sur un vrai appareil, avant le premier établissement :

- [ ] l'écran est relié en moins de deux minutes après l'affichage du code ;
- [ ] un cours déplacé s'affiche en moins d'une minute ;
- [ ] courant coupé 1 minute en journée : la page revient sans clavier ;
- [ ] réseau coupé 5 minutes, puis 20 minutes : l'heure de mise à jour s'affiche, puis les cours s'effacent, puis tout revient ;
- [ ] appareil démarré sans réseau : le message d'attente, puis la page ;
- [ ] mémoire notée matin et soir avec `free -m` : stable sur trois jours ;
- [ ] température notée avec `vcgencmd measure_temp` : moins de 80 °C ;
- [ ] défilement et changements de page sans saccade. Sinon, éteindre les animations de cet écran dans Gadia.
