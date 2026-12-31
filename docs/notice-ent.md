# Relier Gadia à l'ENT : notice pour l'administrateur de l'ENT

Gadia laisse les élèves, les parents et les professeurs entrer depuis l'ENT, sans second mot de passe. Il suit OpenID Connect, comme les autres services de l'ENT. L'ENT dit seulement **qui** se connecte. Gadia décide seul de ce que chacun voit.

## Ce que l'école vous donne

Dans Gadia, « Réglages », puis « Connexion », montre deux adresses après l'enregistrement de l'ENT :

| Adresse | Usage |
|---|---|
| Adresse de retour | L'ENT y renvoie la personne, avec un code qui sert une fois. À enregistrer telle quelle |
| Adresse de déconnexion | L'ENT y prévient Gadia, de serveur à serveur, quand la personne se déconnecte |

La tuile de l'ENT ouvre l'adresse de retour, où `return` devient `start`, **dans un nouvel onglet**. Gadia refuse d'être affiché dans un cadre.

## Ce que vous donnez à l'école

- l'adresse de l'ENT, celle qui précède `/.well-known/openid-configuration` ;
- un identifiant et un **secret**, propres à cette école ;
- si possible, un connecteur d'essai et trois comptes fictifs : élève, parent, professeur.

L'école copie ces valeurs dans Gadia, puis « Essayer » les vérifie. Le secret est chiffré, et n'est plus jamais affiché.

## Réglages du connecteur

| Réglage | Valeur |
|---|---|
| Type | `authorization_code`, client confidentiel |
| Portée | `openid`. Rien d'autre n'est nécessaire |
| Signature du jeton | RS256. Un jeton sans signature est refusé |
| Authentification du client | Dans l'en-tête (`client_secret_basic`), ou dans le corps si l'ENT n'annonce que lui |

Gadia garde un seul élément sur la personne, son identifiant (`sub`). Il doit être **stable** et propre à chaque compte. Le nom est montré une fois, pour éviter une erreur, et n'est pas enregistré. L'e-mail n'est pas lu.

## À vérifier avec le connecteur d'essai

1. `sub` existe pour un élève, un parent et un professeur, et ne change pas d'un jour à l'autre.
2. Un code obtenu avec une autre adresse de retour est refusé. **Sinon, prévenir l'éditeur de l'ENT avant d'ouvrir l'accès.**
3. Un mauvais secret est refusé.
4. L'avis de déconnexion arrive quand la personne quitte l'ENT.
5. Après s'être déconnectée de l'ENT depuis Gadia, la personne revient à la page de connexion de Gadia.

## Réseau

Le serveur de Gadia appelle l'ENT en HTTPS, en sortie. L'ENT appelle l'adresse de déconnexion de Gadia, qui doit donc être joignable depuis Internet.
