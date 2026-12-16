# wkf-flow : réalisation et non-régression — spécification technique

> **Statut au 16 décembre 2026 : lots F0 à F6 réalisés** (cœur 0.2.1, extensions 0.1.0) ; la réalisation et ses écarts sont consignés dans les `travaux.log` et les `CHANGES.md` des deux dépôts. Version 0.3, inchangée sur le fond. Elle accompagne `SPEC-flow.md` version 0.4.

## 1. Objet du document

`SPEC-flow.md` ([R2]) fixe ce que les lots F0 à F6 doivent offrir. Le présent document fixe comment : les modifications de chaque fichier du paquet `wkf`, celles du schéma, la disposition des trois paquets nouveaux et leurs points de contact avec le cœur.

Il fixe aussi la garantie qui conditionne tout le reste : un hôte au commit `c64eb51` qui n'emploie aucun ajout garde exactement le même comportement observable. Il dit comment cette garantie se prouve (témoins figés au commit `c64eb51`, contrôle du schéma), et comment revenir en arrière.

## 2. Périmètre

### 2.1 Couvert

- les modifications du paquet `wkf`, fichier par fichier, pour les lots F0, F1 et F2 (§7.2 à §7.4) ;
- les modifications de `schema/wkf.sql` qu'imposent les champs nouveaux du cœur (§7.2 à §7.4) ;
- la disposition des paquets `wkf-pg`, `wkf-flow` et `wkf-llm`, leurs dépendances et ce qu'ils demandent au cœur (§7.5) ;
- leur distribution : deux dépôts git (le cœur seul, les trois extensions ensemble), paquets opam, numéros de version, ordre de publication, épinglage par l'hôte (§7.6) ;
- les exigences de compatibilité avec un hôte au commit `c64eb51` (§6) ;
- la procédure de non-régression et la procédure de retour arrière (§8) ;
- les amendements à [R2] que la conception détaillée a rendus nécessaires (§13), déjà portés dans sa version 0.2.

### 2.2 Hors périmètre

- le contenu fonctionnel des exigences de [R2], auxquelles ce document renvoie sans les recopier ;
- la montée d'un hôte particulier : celle de l'hôte de référence fait l'objet de [R5] ;
- le cache (lot F7), dont l'existence même est un point ouvert de [R2] (PO-06).

## 3. Documents de référence

- [R1] `SPEC-workflow.md`, dépôt `wkf`, commit `c64eb51`.
- [R2] `SPEC-flow.md`, dépôt `wkf`, version 0.3 du 16 décembre 2026.
- [R3] Le code du dépôt `wkf` au commit `c64eb51` : `lib/`, `schema/wkf.sql`, `test/test_wkf.ml`, `example/`.
- [R4] atdgen 2.16.0, code engendré pour `lib/definition.atd` et `lib/state.atd` (`_build/default/lib/*_j.ml`), lu le 15 décembre 2026 : un champ `~` égal à sa valeur par défaut n'est pas écrit (`definition_j.ml`, l. 393 : `if x.max_cost <> 0 then`) ; un champ inconnu est ignoré à la lecture (`Yojson.Safe.skip_json`).
- [R5] Dépôt de l'hôte de référence, `doc/specs/SPEC-wkf-flow.md`, version 0.1 du 15 décembre 2026.
- [R6] PostgreSQL 18.7, version de l'environnement de recette.
- [R7] Manuel OCaml 5.3, avertissements 8 (filtrage non exhaustif) et 9 (champs absents d'un motif d'enregistrement).

Le vocabulaire normatif (DOIT, DEVRAIT, PEUT) est celui de [R2] §3.1.

## 4. Terminologie

**Graphe ancien** : graphe dont la définition n'emploie aucun champ introduit par [R2] (`retry`, `timeout_ms`, `defaults`, `max_visits`, `loop`) et dont aucun nœud ne nomme un handler des paquets nouveaux.

**Comportement observable** : pour un scénario donné, le quintuplet formé par le résultat du chargement (erreurs et avertissements, par leurs textes `string_of_error` et `string_of_warning`), la suite des événements (`Event.level` et `Event.to_string`), la suite des états passés au point de reprise (`State.to_json_string`), l'issue (`Engine.string_of_outcome`) et la trace (`Trail.to_json`).

**Scénario** : un graphe, des handlers de test déterministes, un contexte, et éventuellement un point de coupure (le point de reprise refuse sa k-ième écriture) suivi d'une reprise depuis le dernier état écrit.

**Témoin** : fichier qui consigne le comportement observable d'un scénario, capturé au commit `c64eb51` et versionné.

**Rupture de source** : modification d'un type ou d'une signature publics qui empêche un code hôte de compiler sans retouche.

**Rupture de comportement** : modification du comportement observable d'un scénario sur graphe ancien.

## 5. Contexte et existant

### 5.1 Le paquet au commit `c64eb51`

Mesuré le 15 décembre 2026 :

- `dune test` exécute 68 cas Alcotest répartis en 11 groupes, en 0,003 s ; `check_separation.sh` passe ;
- `wkf.ml` expose neuf modules (`Graph`, `Registry`, `Loaded`, `Cost`, `Engine`, `Trail`, `State`, `Event`, `Dot`) ; `Dag` est interne ;
- la marche est une seule fonction récursive à fermetures (`engine.ml`, l. 14 à 261) ; le choix du successeur est écrit dans `succeeded` (l. 158 à 216) et l'application du prix dans `apply_price` (l. 89 à 110) ; [R2] EXG-FON-010 exige que `State.patch` réutilise ce code, qui n'est aujourd'hui atteignable que de l'intérieur de la marche ;
- `Cost` replie l'ordre topologique inverse (`cost.ml`, l. 6 à 20), calcul qui n'a de sens que sur un graphe acyclique ;
- `wkf_save_state` n'insère que les étapes de rang supérieur au nombre d'étapes déjà stockées (`schema/wkf.sql`, l. 315 à 323) : elle suppose qu'une trace ne fait que s'allonger, ce qu'un rejeu (`State.rewind`) sur la même traversée contredirait sans erreur ;
- la contrainte `a_route_is_not_a_loop` de `wkf_route` refuse toute route d'un nœud vers lui-même, y compris une boucle déclarée ;
- `wkf_graph_json` écrit toujours `max_cost`, `on_failure`, `on_resume`, `start` et `terminal`, même à leur valeur par défaut ; l'écriture par atdgen les omet ([R4]).

### 5.2 L'hôte de référence

Relevé le 15 décembre 2026 sur sa base de développement et son code ([R5] §5 en donne le détail) : treize graphes en base, douze actifs, tous à `node_budget` 8 ; aucun appel à `Cost`, à `Engine.resume` ni à `steps_from` ; trois filtrages par motif sur `Engine.outcome`, sans cas attrape-tout ; un profil de compilation où l'avertissement 8 est une erreur, y compris pour l'image de production, construite dans le profil par défaut.

## 6. Exigences de compatibilité

### 6.1 Exigences

**EXG-COMP-001** — Un graphe ancien lu par `Graph.of_json_string` puis réécrit par `Definition_j.string_of_graph` DOIT produire le même texte qu'au commit `c64eb51`.
**Justification** : l'empreinte d'EXG-FON-008 se calcule sur cette écriture ; un champ nouveau écrit à sa valeur par défaut changerait l'empreinte de tous les graphes existants.
**Critère d'acceptation** : témoins de sérialisation du corpus (§8.1) ; tout champ nouveau est déclaré `?` (option) ou `~` (défaut), ce que [R4] suffit à rendre absent de l'écriture.

**EXG-COMP-002** — Le chargement d'un graphe ancien, valide ou non, DOIT rendre les mêmes erreurs et les mêmes avertissements, dans le même ordre et avec les mêmes textes, qu'au commit `c64eb51`.
**Justification** : un hôte qui refuse de démarrer sur une erreur de chargement, ou qui teste ses textes, ne doit voir aucune différence.
**Critère d'acceptation** : témoins de chargement du corpus.

**EXG-COMP-003** — Le comportement observable de tout scénario sur graphe ancien DOIT être identique à son témoin, aux seules différences admises du §6.2.
**Justification** : c'est la garantie elle-même ; l'énumérer par fonction laisserait passer ce que personne n'a pensé à énumérer.
**Critère d'acceptation** : la suite « témoins c64eb51 » (§8.1) passe à chaque lot.

**EXG-COMP-004** — Les textes rendus par `Loaded.string_of_error`, `Loaded.string_of_warning`, `Event.to_string`, `Engine.string_of_outcome` et `State.string_of_mismatch` NE DOIVENT PAS changer pour les cas existants. `Event.to_string` NE DOIT PAS inclure la sortie d'un nœud.
**Justification** : un hôte les journalise et les teste ; une sortie de nœud peut peser plusieurs centaines de kilooctets et porter des données personnelles, qu'un journal n'a pas à recevoir.
**Critère d'acceptation** : témoins ; test qui vérifie que le texte de `Node_finished` ne contient aucun champ de la sortie.

**EXG-COMP-005** — `Dot.of_graph`, `Dot.of_loaded` et `Dot.to_file` DOIVENT produire le même texte qu'au commit `c64eb51` pour un graphe ancien.
**Justification** : un hôte compare ou versionne ses dessins ; l'hôte de référence en a une suite ([R5]).
**Critère d'acceptation** : témoins de dessin du corpus, avec et sans `~annotate`.

**EXG-COMP-006** — Pour un graphe ancien sans nœud ouvert dont le plus long chemin compte au plus `node_budget` nœuds, `Cost.of_node`, `Cost.from_start`, `Cost.table` et `Cost.steps_from` DOIVENT rendre les valeurs du commit `c64eb51`, et `Cost.string_of_verdict` le même texte.
**Justification** : sur un tel graphe, tout chemin compte au plus `node_budget` nœuds, donc la borne par parcours bornés d'EXG-FON-020 égale le plus long chemin ; une différence serait une erreur de réalisation.
**Critère d'acceptation** : témoins de coût sur les graphes fermés du corpus ; sur les graphes à nœud ouvert, propriété « borne nouvelle ≥ minorant ancien ».

**EXG-COMP-007** — Un état écrit au commit `c64eb51` DOIT être relu et repris par la nouvelle version ; un état écrit par la nouvelle version pour un graphe ancien DOIT être relu sans erreur par le lecteur du commit `c64eb51`.
**Justification** : la première moitié est la reprise après montée ; la seconde est le retour arrière (§8.5).
**Critère d'acceptation** : test croisé : les états du corpus écrits par la nouvelle version sont relus par le lecteur `State_j` du commit `c64eb51`, conservé dans `test/temoins/` ; [R4] garantit qu'il ignore les champs inconnus, le test le vérifie.

**EXG-COMP-008** — Le fichier `schema/wkf.sql` de chaque lot, appliqué sur une base au schéma du commit `c64eb51` qui contient des graphes et des traversées, NE DOIT perdre aucune ligne, DOIT être rejouable deux fois de suite, et DOIT laisser `wkf_graph_json` rendre, pour chaque graphe existant, le même `jsonb` qu'avant. `wkf_graph_json`, `wkf_traversal_open`, `wkf_save_state` et `wkf_traversal_state` DOIVENT garder leur signature.
**Justification** : un hôte applique le fichier entier à chaque déploiement ([R1] §10.2).
**Critère d'acceptation** : script de §8.3.

**EXG-COMP-009** — L'ordre de déploiement du binaire et du schéma DOIT être indifférent pour un graphe ancien : un binaire nouveau sur un schéma ancien, et un binaire ancien sur un schéma nouveau, écrivent et relisent leurs états sans erreur.
**Justification** : un déploiement applique le schéma puis redémarre le service, ou l'inverse ; une montée qui dépend de l'ordre échoue une fois sur deux.
**Critère d'acceptation** : script de §8.3, cas croisés : `wkf_save_state` nouvelle reçoit un état sans champ nouveau, `wkf_save_state` ancienne reçoit un état qui en porte ; les deux réussissent et `wkf_traversal_state` rend un état que les deux lecteurs relisent.

**EXG-COMP-010** — Les ruptures de source DOIVENT se limiter à la liste du §7.1. En particulier la signature `Registry.HANDLER` NE DOIT PAS changer, et `Engine.run` et `Engine.resume` NE DOIVENT recevoir que des arguments optionnels.
**Justification** : tous les handlers d'un hôte reposent sur `HANDLER` ; un argument obligatoire ajouté casse chaque appel.
**Critère d'acceptation** : `example/` compile sans retouche à chaque lot, hors les filtrages que le §7.1 nomme.

**EXG-COMP-011** — Un handler d'un hôte existant qui rendrait déjà l'un des champs réservés nouveaux DOIT produire une panne qui nomme le champ, jamais un changement de déroulé silencieux. `CHANGES.md` DOIT lister ces champs et le geste de vérification chez l'hôte.
**Justification** : le chargement ne voit pas les sorties ; seule l'exécution les voit. `await` sur un nœud `on_resume: fail` (le défaut) interrompt la traversée en nommant le champ (EXG-FON-007) ; `retryable` n'a d'effet que sur un nœud qui déclare `retry` ; `pending` n'est lu qu'avec `await`. Aucun des trois ne change donc le déroulé d'un graphe ancien sans le dire.
**Critère d'acceptation** : un handler de test rend `{"await": "x"}` dans un graphe ancien : la traversée est interrompue, et le motif nomme `await` et `on_resume: rerun`.

**EXG-COMP-012** — Le paquet `wkf` NE DOIT recevoir aucune dépendance nouvelle autre que la bibliothèque `lwt.unix`, qui appartient au paquet opam `lwt` déjà déclaré.
**Justification** : `caqti` et les types de messages de modèle vivent dans leurs paquets (CC-01 de [R2]).
**Critère d'acceptation** : `depends` du paquet `wkf` dans `dune-project` identique à celui du commit `c64eb51`, à l'ajout de `bisect_ppx` près si PO-R1 le retient.

**EXG-COMP-013** — Sur une traversée de huit nœuds à handlers immédiats et sans point de reprise, la durée médiane par nœud NE DOIT PAS augmenter de plus de 20 µs par rapport au commit `c64eb51`.
**Justification** : les ajouts posent une clé Lwt par exécution de handler et tiennent un compte de visites ; le surcoût doit rester négligeable devant un appel de service extérieur, sans que ce document en fasse un objectif d'optimisation.
**Critère d'acceptation** : banc de 10 000 traversées dans `test/`, médianes avant et après consignées dans `travaux.log`.

### 6.2 Différences admises sur un graphe ancien

| Différence | Lot | Où elle se voit | Pourquoi elle est admise |
|---|---|---|---|
| `Event.Node_finished` porte `output` | F0 | filtrage par motif sur l'événement ; pas dans `to_string` | EXG-FON-001 |
| les états portent `graph_digest` | F0 | JSON des états, colonne `wkf_traversal.graph_digest` | EXG-FON-008 ; ignoré par le lecteur ancien (EXG-COMP-007) |
| borne d'un graphe à nœud ouvert finie et supérieure ou égale à l'ancien minorant ; verdict `Within` ou `Over` avec `coarse` non vide au lieu d'`Unbounded` | F2 | `Cost` | EXG-FON-020 et 022 : l'ancien nombre n'était qu'un minorant |
| `steps_from` d'un nœud qui atteint un nœud ouvert : au plus le plafond restant, au moins l'ancienne valeur | F2 | `Cost.steps_from` | EXG-FON-023 |

Toute autre différence constatée par la suite des témoins est une régression.

## 7. Conception détaillée

### 7.1 Ruptures de source

| Type ou fonction | Avant (`c64eb51`) | Après | Lot | Effet chez un hôte | Geste |
|---|---|---|---|---|---|
| `Event.t`, cas `Node_finished` | `{ node; handler }` | `{ node; handler; output }` | F0 | un motif qui énumère les champs sans `; _` déclenche l'avertissement 9 | ajouter `; _` |
| `Event.t` | 16 constructeurs | constructeurs ajoutés (§7.2, §7.3, §7.4) | F0 à F2 | un filtrage exhaustif sans cas attrape-tout déclenche l'avertissement 8 | traiter les cas, ou passer par `level` et `to_string` |
| `Engine.outcome` | `Completed`, `Interrupted`, `Suspended` | `Drained` ajouté ; `Suspended` reçoit `pending` | F0 | avertissement 8 sur tout filtrage exhaustif ; avertissement 9 sur un motif `Suspended` sans `; _` | traiter `Drained` |
| `State.t` | 8 champs | `graph_digest`, `pending` ajoutés | F0 | un enregistrement construit littéralement ne compile plus | construire par `State.of_json_string` ou compléter |
| `State.mismatch` | 4 constructeurs | `Graph_changed` ajouté | F0 | avertissement 8 | traiter le cas |
| `Trail.step` | 4 champs | `attempts` ajouté | F1 | un enregistrement construit littéralement ne compile plus | compléter avec `attempts = 1` |
| `Loaded.error` | 12 constructeurs | `Retry_without_rerun`, `Invalid_policy` (F1), `Invalid_max_visits` (F2), `Unknown_graph_reference` (F4) | F1, F2, F4 | avertissement 8 si filtré | passer par `string_of_error` |
| `Loaded.warning` | 4 constructeurs | `Loop_without_limit` | F2 | avertissement 8 si filtré | passer par `string_of_warning` |
| `Loaded.node` | 5 champs | `policy`, `max_visits`, `cost` ajoutés | F1, F2, F4 | aucun : le type est `private`, on n'en construit pas | — |
| `Cost.verdict` | `Within`, `Over`, `Unbounded` | `Within` et `Over` avec `coarse` ; `Unbounded` retiré | F2 | tout filtrage sur `Unbounded` ne compile plus | lire `coarse` |
| `Definition.node`, `edge`, `route`, `graph` | — | champs `?` et `~` ajoutés | F1, F2 | un enregistrement construit littéralement ne compile plus | construire par JSON, ou compléter |

Chaque ligne DOIT figurer dans `CHANGES.md` avec son geste (EXG-EXP-006 de [R2]).

### 7.2 Lot F0 — observer, arrêter, rejouer

**F0.1 `lib/rules.ml` (nouveau, interne).** Toute lecture des champs réservés d'une sortie et toute décision qui en découle quittent `engine.ml` pour ce module, sans Lwt ni événement :

```ocaml
type reading = {
  next : [ `Absent | `End | `Node of string ];
  price : int option;
  failure : string option;
  suspend : string option;
  await : string option;
  pending : Yojson.Safe.t option;
  retryable : bool;                         (* faux seulement si "retryable": false *)
}
val read : Yojson.Safe.t -> (reading, string) result      (* Error nomme le champ et le type attendu *)

type decision = Go of string | End | Refused of string    (* Refused porte le motif, texte de c64eb51 *)
val route : Loaded.node -> reading -> decision

type price_change = Unchanged | Set of int | Lowered of int * int | Raise_refused of int * int
val price : current:int option -> int option -> int option * price_change
```

La marche appelle `read`, `route` et `price`, puis émet les événements correspondants ; `State.patch` (F0.6) appelle les mêmes. Les motifs de `Refused` et de `read` DOIVENT reprendre mot pour mot les textes de `engine.ml` au commit `c64eb51` (EXG-COMP-004).

**F0.2 `lib/run.ml` et `run.mli` (nouveaux, publics : `Wkf.Run`).** Une clé Lwt porte, pendant l'exécution d'un handler, un enregistrement `{ info; sink; mutable closed }` :

```ocaml
type info = { graph : string; node : string; visit : int; visited : int; budget : int; attempt : int }
val info : unit -> info option
val emit : Yojson.Safe.t -> unit
```

La marche pose la clé par `Lwt.with_value` autour de chaque exécution de handler. `emit` appelle `sink`, qui produit `Node_emitted { node; visit; attempt; payload }` par `on_event`, de façon synchrone, ce qui garantit l'ordre d'EXG-FON-002. Quand la promesse du handler est résolue, la marche passe `closed` à vrai ; un `emit` appelé après, depuis une promesse que le handler a laissée courir, DOIT lever `Invalid_argument` en nommant le nœud et en disant que le nœud a déjà rendu sa sortie. Hors de toute traversée, `emit` lève l'exception d'EXG-FON-003.

**F0.3 `lib/control.ml` et `control.mli` (nouveaux, publics : `Wkf.Control`).** `type t`, `create : unit -> t`, `request_drain : t -> string -> unit`. La marche consulte le contrôle dans `go`, après avoir écrit le point de reprise `ready` du nœud suivant : une demande en attente rend `Drained { trail; node; reason; price }` et émet `Traversal_drained`. Un nœud en vol n'est jamais interrompu par un drain.

**F0.4 `lib/engine.ml`.**

1. Un compte de visites par nœud (`(string, int) Hashtbl.t`) est tenu par la marche. À la reprise, il se reconstruit en comptant les étapes de la trace par nom de nœud.
2. `execute` pose la clé de `Run` (F0.2).
3. `succeeded` lit la sortie par `Rules.read` **avant** d'ajouter l'étape à la trace : une sortie qui porte `await` n'ajoute aucune étape (EXG-FON-006). Si le nœud n'est pas `on_resume: rerun`, la traversée est interrompue par le motif d'EXG-FON-007. Sinon `visited` est décrémenté de un, l'état `suspended` est écrit sur ce nœud avec `pending`, et l'issue est `Suspended { node = ce nœud; pending; … }`. Une reprise le rejoue et compte alors la visite.
4. `Node_finished` porte `output`.
5. Le constructeur d'état ajoute `graph_digest = Loaded.digest loaded` et `pending`.
6. `run` et `resume` reçoivent `?control` ; `resume` reçoit `?accept_changed` qu'il passe à `State.check`.

**F0.5 `lib/loaded.ml`.** `of_graph` calcule une fois l'empreinte du graphe : MD5 hexadécimal de `Definition_j.string_of_graph` appliqué au graphe dont chaque `config` a ses clés triées récursivement. `val digest : t -> string`. Le tri rend l'empreinte indépendante de l'ordre des clés du stockage (CC-R09).

**F0.6 `lib/state.ml` et `state.mli`.** `check : ?accept_changed:bool -> Loaded.t -> t -> (string, mismatch) result` ; le refus `Graph_changed { node; expected; found }`. Un état sans `graph_digest` est accepté et la marche émet `Resumed_without_digest`. `rewind : t -> step:int -> t` (EXG-FON-009). `patch : Loaded.t -> t -> as_node:string -> output:Yojson.Safe.t -> (t, string) result` (EXG-FON-010), écrit sur `Rules.read`, `Rules.route` et `Rules.price` ; `State` dépend désormais de `Rules`, qui dépend de `Loaded`, ce qui ne crée pas de dépendance circulaire.

**F0.7 `lib/state.atd`.** `state` reçoit `?graph_digest : string option` et `?pending : json option`. Absents de l'écriture quand ils valent `None` ([R4]).

**F0.8 `lib/event.ml` et `event.mli`.**

| Constructeur | Niveau | Texte |
|---|---|---|
| `Node_finished { node; handler; output }` | `Info` | inchangé ; la sortie n'y figure pas |
| `Node_emitted { node; visit; attempt; payload }` | `Info` | `node "n" emitted (visit v, attempt a)` |
| `Drain_requested { reason }` | `Info` | `drain requested: <raison>` |
| `Traversal_drained { node; reason }` | `Info` | `drained before "n": <raison>` |
| `Traversal_awaiting { node; reason }` | `Info` | `awaiting at "n": <raison>` |
| `Resumed_without_digest { graph; node }` | `Warning` | `resumed "n" of graph "g" from a state that carries no graph digest` |

**F0.9 `schema/wkf.sql`.** Ajouts, chacun rejouable :

- `alter table wkf_traversal add column if not exists graph_digest text` et `add column if not exists pending jsonb` ;
- `wkf_save_state` écrit `graph_digest` et `pending`, et DOIT refuser un état dont la trace compte moins d'étapes que la traversée n'en a stocké, par `raise exception` qui nomme la traversée et les deux nombres et renvoie au rejeu par branche (EXG-FON-107). Sans ce refus, un rejeu sur la même traversée laisserait en base des étapes que l'état ne porte plus ;
- `wkf_traversal_state` rend `graph_digest` et `pending` quand ils ne sont pas nuls, et les omet sinon, comme il le fait déjà pour `node`, `price` et `reason`.

**F0.10 Tests ajoutés.** Un groupe par exigence F0 de [R2] (EXG-FON-001 à 010) et par refus nouveau : émission après le retour du nœud, état raccourci refusé par `wkf_save_state` (test SQL de §8.3), collision de champ réservé (EXG-COMP-011).

### 7.3 Lot F1 — retentative, délai, défauts

**F1.1 `lib/definition.atd`.**

```
type retry = {
  max_attempts : int;
  ~initial_ms <ocaml default="500"> : int;
  ~backoff <ocaml default="2.0"> : float;
  ~max_ms <ocaml default="128000"> : int;
  ~jitter <ocaml default="true"> : bool;
}
type defaults = { ?retry : retry option; ?timeout_ms : int option }
```

`node` reçoit `?retry : retry option` et `?timeout_ms : int option` ; `graph` reçoit `?defaults : defaults option`.

**F1.2 `lib/policy.ml` et `policy.mli` (nouveaux, publics : `Wkf.Policy`).**

```ocaml
type t = { attempts : int; retry : Definition.retry option; timeout_ms : int option }
val effective : Definition.t -> Definition.node -> t          (* le nœud l'emporte sur defaults *)
val delay_ms : Definition.retry -> attempt:int -> draw:float -> int
```

`delay_ms` est pure : `draw` est le tirage uniforme dans [0,5 ; 1] quand `jitter` est vrai, ignoré sinon. La marche tire `draw` par `Random.State` d'un état propre à la traversée, initialisé par `?seed` (argument optionnel de `run` et `resume`, aléatoire par défaut), pour que les tests soient reproductibles.

**F1.3 `lib/loaded.ml`.** `Loaded.node` reçoit `policy : Policy.t`. Erreurs nouvelles : `Retry_without_rerun of string` (EXG-FON-012), y compris quand la politique vient de `defaults` ; `Invalid_policy of { node : string; field : string; message : string }` pour `max_attempts < 1`, `initial_ms < 0`, `backoff < 1.0`, `max_ms < initial_ms`, `timeout_ms <= 0`, avec `node = "defaults"` pour une valeur du graphe.

**F1.4 `lib/engine.ml`.** `execute` devient une boucle sur les tentatives :

1. tentative `a` de 1 à `policy.attempts`, sous la clé de `Run` avec `attempt = a` ;
2. avec délai, le handler est mis en concurrence avec `sleep (timeout_ms / 1000)` par `Lwt.pick` ; le perdant est annulé ; le délai dépassé rend l'erreur `node "n" timed out after N ms` ;
3. une erreur (`Error`, exception autre que `Lwt.Canceled` venue du délai, champ `failure`) est retentée si `a < attempts` et si la sortie ne porte pas `"retryable": false` : la marche émet `Node_retry_scheduled { node; attempt = a; delay_ms; message }`, attend `sleep (delay_ms / 1000)`, et recommence ;
4. le succès ou l'échec final ajoute **une** étape, avec `attempts = a` ; `Node_failed` n'est émis qu'une fois, après la dernière tentative ;
5. aucun point de reprise n'est écrit entre deux tentatives (CC-R04) : une coupure pendant la tentative `a` laisse l'état `running` écrit avant la première, et une reprise d'un nœud `rerun` recommence à la tentative 1.

`run` et `resume` reçoivent `?sleep` (EXG-FON-016) et `?seed`.

**F1.5 `lib/state.atd`.** `step` reçoit `~attempts <ocaml default="1"> : int`, absent de l'écriture quand il vaut 1 ([R4]), ce qui garde identiques les états des graphes anciens (EXG-COMP-003).

**F1.6 `lib/cost.ml`.** Le coût propre d'un nœud devient `max_cost × policy.attempts` (EXG-FON-017). Le calcul reste celui de `c64eb51` jusqu'au lot F2.

**F1.7 `lib/event.ml`.** `Node_retry_scheduled` : niveau `Warning`, texte `node "n" failed (attempt a of m): <message>; retrying in d ms`.

**F1.8 `lib/dune`.** `(libraries lwt lwt.unix yojson atdgen-runtime ocamlgraph)`. Le `depends` du `dune-project` ne change pas : `lwt.unix` appartient au paquet `lwt` (EXG-COMP-012).

**F1.9 `schema/wkf.sql`.** Des colonnes typées plutôt qu'un `jsonb` (CC-R03) :

- `wkf_node` : `retry_max_attempts int`, `retry_initial_ms int`, `retry_backoff numeric`, `retry_max_ms int`, `retry_jitter boolean`, `timeout_ms int`, toutes nullables, avec les contraintes `retry_max_attempts >= 1`, `retry_initial_ms >= 0`, `retry_backoff >= 1`, `retry_max_ms >= retry_initial_ms`, `timeout_ms > 0`, et une contrainte qui exige les quatre réglages nuls quand `retry_max_attempts` l'est ;
- `wkf_graph` : les mêmes colonnes préfixées `default_` ;
- `wkf_traversal_step` : `attempts int not null default 1` ;
- `wkf_graph_json` n'émet `retry`, `timeout_ms` et `defaults` que lorsque les colonnes ne sont pas nulles, et n'émet dans `retry` que les réglages non nuls ;
- `wkf_save_state` écrit `attempts` (1 s'il est absent) ; `wkf_traversal_state` ne l'émet que s'il diffère de 1.

Chaque colonne s'ajoute par `alter table … add column if not exists` ; chaque contrainte nommée par un bloc `DO` qui intercepte `duplicate_object`, PostgreSQL n'ayant pas d'`add constraint if not exists`.

### 7.4 Lot F2 — cycles déclarés et bornes

**F2.1 `lib/definition.atd`.** `edge` et `route` reçoivent `~loop : bool` ; `node` reçoit `?max_visits : int option`.

**F2.2 `lib/dag.ml`.** `of_definition` construit deux graphes : le graphe complet (arêtes, branches de repli, routes, boucles comprises) et le graphe sans les arêtes et routes `loop`. `cycles` s'applique au second (EXG-FON-018) ; les composantes fortement connexes du premier servent à la borne par composantes (EXG-FON-021). `reverse_topological` n'a plus d'appelant et est retiré.

**F2.3 `lib/loaded.ml`.** `Loaded.node` reçoit `max_visits : int option` ; erreur `Invalid_max_visits of { node; value }` pour une valeur inférieure à 1 ; avertissement `Loop_without_limit of string list` pour une composante non triviale du graphe complet dont un nœud au moins ne déclare pas `max_visits`, la borne de cette composante retombant alors sur le plafond. `successors` rend les successeurs dans le graphe complet. Le texte de `Cycle` ne change pas.

**F2.4 `lib/engine.ml`.** Avant d'exécuter le handler d'un nœud à `max_visits` déjà atteint, la marche émet `Visit_limit_reached { node; limit }` (niveau `Warning`) et traite le nœud comme échoué, avec la sortie `{}` et le motif `visit limit of N reached`, que sa politique `on_failure` prend en charge. Cette visite refusée compte dans `visited` et laisse une étape d'échec dans la trace (CC-R05).

**F2.5 `lib/cost.ml`.** Réécriture :

1. `walk_bound` : programmation dynamique sur (nœud, nœuds restants) de 1 à `node_budget` ; `f(n, 1) = c(n)` ; `f(n, k) = c(n) + max(0, max f(s, k-1))` sur les successeurs `s` de `Loaded.successors`, un nœud ouvert ayant pour successeurs tous les nœuds ; un nœud terminal n'a pas de successeur ;
2. `component_bound` : si chaque composante non triviale déclare `max_visits` sur tous ses nœuds, plus long chemin du graphe condensé, une composante pesant `Σ max_visits × c(n)` ;
3. borne retenue : le minimum des deux ; `coarse` : les nœuds ouverts atteints par un parcours qui réalise la borne ;
4. `of_node`, `from_start` et `table` gardent leurs signatures et rendent `walk_bound` (ou le minimum, depuis le départ) ;
5. `steps_from : ?visited:int -> Loaded.t -> string -> int option`, même calcul à coûts unitaires, plafonné à `node_budget − visited` ;
6. `type verdict = Within of { cost; price; coarse : string list } | Over of { cost; price; coarse : string list }` ; `string_of_verdict` garde le texte de `c64eb51` quand `coarse = []` (EXG-COMP-006) et nomme les nœuds de `coarse` sinon.

Le coût du calcul est en O(`node_budget` × (V + E)) : 50 × 600 opérations pour le graphe d'EXG-PERF-001.

**F2.6 `lib/dot.ml`.** Une arête ou une route `loop` est tracée en trait gras avec l'étiquette `loop` ; `max_visits N` s'écrit sous le nom du nœud (EXG-FON-024). Rien d'autre ne change dans le texte produit (EXG-COMP-005).

**F2.7 `schema/wkf.sql`.**

- `wkf_edge` et `wkf_route` : `loop boolean not null default false` ;
- `wkf_node` : `max_visits int`, contrainte `max_visits >= 1` ;
- la contrainte `a_route_is_not_a_loop` est remplacée par `a_route_loops_only_when_declared check (loop or to_node is distinct from from_node)`, dans le `create table` pour une base neuve et par `drop constraint if exists` suivi d'un ajout en bloc `DO` pour une base existante ;
- `wkf_graph_json` n'émet `loop` que s'il est vrai et `max_visits` que s'il n'est pas nul.

### 7.5 Lots F3 à F6 — les paquets nouveaux

**Dépendances.** `wkf` ← `wkf-flow` ← `wkf-pg` ; `wkf-flow` ← `wkf-llm`. `wkf-flow` n'a pas d'autre dépendance que `wkf`, `lwt` et `yojson` ; `wkf-pg` ajoute `caqti`, `caqti-lwt` et `caqti-driver-postgresql` ; `wkf-llm` ajoute `atdgen-runtime`. `wkf` vit dans son dépôt, qui ne contient que lui ; les trois autres paquets vivent ensemble dans un second dépôt, celui des extensions, et partagent son `dune-project` (CC-01 de [R2], CC-R11). Le premier ne connaît pas le second ; le second épingle le premier. La distribution est décrite en §7.6.

**Ce que les paquets demandent au cœur.**

| Besoin | Fourni par | Lot du cœur |
|---|---|---|
| flux de jetons, parties `Custom` | `Run.emit` | F0 |
| sortie de boucle propre, numéro de tentative | `Run.info` | F0 |
| attente d'une fille | champ `await` et `pending` | F0 |
| rejeu, tests sur état construit | `State.rewind`, `State.patch` | F0 |
| reprise contrôlée après changement de graphe | `Engine.resume ?accept_changed` | F0 |
| borne d'un nœud composite | crochet `BOUNDED` (ci-dessous) | F4 |

**Crochet `BOUNDED` (cœur, lot F4).** `Registry` reçoit :

```ocaml
module type BOUNDED = sig
  include HANDLER
  val references : config -> string list                     (* graphes joués par ce nœud *)
  val bound : config -> bound_of:(string -> int) -> int      (* borne du nœud, d'après celles des graphes joués *)
end
val register_bounded : ?registry:t -> (module BOUNDED) -> unit
```

`Loaded.of_graph` reçoit `?bound_of:(string -> int option)`. Pour un nœud `BOUNDED`, il calcule `cost = bound config ~bound_of`, avertit si le `max_cost` déclaré est inférieur et retient le calcul (EXG-FON-206) ; un graphe référencé que `bound_of` ne connaît pas est l'erreur `Unknown_graph_reference { node; graph }`. `Cost` lit `Loaded.node.cost` au lieu de `definition.max_cost`. L'ordre de chargement et le refus des cycles de références entre graphes relèvent de `Catalog`, dans `wkf-flow` (CC-R07).

**`wkf-flow` (F4, F5).** Un module par fonction de [R2] : `Checkpointer` (signature et implémentation en mémoire, EXG-FON-201), `Runner` (202, 208, 211), `Catalog` (chargement d'un ensemble de graphes dans l'ordre de leurs références, refus `Graph_reference_cycle` qui nomme le cycle, 206), `Subgraph` (203, 204), `Fanout` (205), `Interrupt` (207, 209), `View` (210), `Stream` (211), `Store` (signature et implémentation en mémoire, 212, 213), `Testing` (214).

**`wkf-pg` (F3, F5).** `Loader` (EXG-FON-101), `Checkpointer_pg` (102 à 104, 109), `Recovery` (106), `Fork` (107), `Thread` (108), `Store_pg` (114). Son schéma est un fichier à part, `wkf-pg/schema/wkf_pg.sql`, installé dans `share/wkf-pg`, appliqué après `schema/wkf.sql` (CC-R08) : tables `wkf_checkpoint`, `wkf_thread`, `wkf_answer`, `wkf_store` ; colonnes de filiation de `wkf_traversal` (EXG-FON-105) ; fonction `wkf_purge` (110) ; fonction `wkf_pg_save_state`, qui appelle `wkf_save_state` et ajoute la ligne d'historique dans le même appel, donc dans la même transaction (103). Un hôte qui n'applique pas ce fichier garde un schéma où seules les colonnes du cœur (§7.2 à §7.4) ont été ajoutées.

**`wkf-llm` (F6).** `Message` (ATD, EXG-FON-301), `Messages` (réducteur), `Tool` (303), `Model` (304), `Middleware` (306), `Model_call` et `Tool_node` (305, 307), `Agent` (305). Ses tests s'écrivent avec `Wkf_flow.Testing`.

**Séparation.** `check_separation.sh` du dépôt `wkf` garde ses cibles : le cœur n'apprend pas l'existence des extensions. Le dépôt des extensions a son propre `check_separation.sh`, qui interdit les mêmes mots du domaine de l'hôte et couvre `wkf-flow`, `wkf-pg` et `wkf-llm` (EXG-EXP-003 de [R2]).

### 7.6 Distribution : deux dépôts, quatre paquets opam, numéros de version, épinglage

**Situation au commit `c64eb51`.** Un dépôt git (`git@github.com:ontologiae/wkf.git`), un paquet opam (`wkf`), absent d'opam-repository, sans numéro de version : épinglé, il s'installe en version `dev`. L'hôte l'épingle sur un commit (`opam pin add wkf git+https://github.com/ontologiae/wkf.git#<commit>`) ; en développement, par un pin local de type `path` (`opam pin add --kind=path wkf ../ocaml_wkf/wkf`), qu'il faut réinstaller après chaque modification, un pin ne suivant pas l'arbre source. Le seul fichier `.opam` est `wkf.opam`, engendré par `dune` à partir de `dune-project`. Aucun dépôt opam n'est publié ni tenu : le pin suffit, et c'est aussi le mode de `swisseph_astaum`.

**Disposition retenue (CC-R11).** Deux dépôts :

| Dépôt | Paquets opam | Lots | Contenu |
|---|---|---|---|
| `wkf` (existant, projet indépendant) | `wkf` | F0, F1, F2, crochet `BOUNDED` de F4 | le cœur, sans stockage ni domaine ; ses specs tant que le second dépôt n'existe pas (PO-R5) |
| dépôt des extensions (à créer au lot F3, nom : PO-R4) | `wkf-flow`, `wkf-pg`, `wkf-llm` | F3 à F6 | un seul `dune-project`, trois stanzas `(package …)`, trois fichiers `.opam` engendrés |

**Mesuré le 16 décembre 2026**, avec opam 2.5.0, sur des dépôts git jetables à trois et à un fichier `.opam` (résultats consignés dans `travaux.log` du dépôt `wkf`) et sur le dépôt `wkf` lui-même :

- `dune` écrit `(version X)` de `dune-project` dans le champ `version:` du `.opam` engendré, et un pin sur un commit qui porte ce champ s'installe dans cette version (`wkf.0.1.0`), non en `dev` ;
- `opam pin add -n -y git+<url>` sur un dépôt à trois `.opam` épingle les trois paquets sur le même commit ; `opam pin add -n <paquet> git+<url>` n'en épingle qu'un ;
- une dépendance `"wkf" {>= "0.2.0" & < "0.3.0"}` d'un paquet d'un second dépôt est vérifiée contre le `wkf` épinglé : `wkf` en 0.1.0, en 0.3.0 ou en `dev` est refusé (« no matching version »), 0.2.0 et 0.2.1 sont acceptés ; le conflit de `dev` ne nomme que la borne haute, d'où l'on déduit qu'opam le classe au-dessus de tout numéro et qu'une borne basse seule le laisserait passer ;
- une version préliminaire `0.2.0~f0` est refusée par `>= 0.2.0` et `0.2.0` est accepté : `~` ordonne comme l'exige la section suivante.

**Le contrat entre les deux dépôts.** Ce que les extensions demandent au cœur est une liste finie : le tableau de §7.5 (`Run.emit`, `Run.info`, `await` et `pending`, `State.rewind`, `State.patch`, `Engine.resume ?accept_changed`, `BOUNDED`) et les ruptures de §7.1. Cette liste et le numéro de version de `wkf` sont le seul lien ; un changement de l'une sans élévation de l'autre est une faute.

**Numérotation de `wkf`.** `(version X.Y.Z)` dans `dune-project`. Tant que X vaut 0 : Y s'élève pour toute modification du contrat ci-dessus et pour toute rupture de §7.1 ; Z s'élève pour le reste. Les lots F0, F1 et F2 et le crochet `BOUNDED` sont livrés dans la série 0.2 : leurs commits portent `0.2.0~f0`, `0.2.0~f1`, `0.2.0~f2` ; le commit qui ferme le crochet porte `0.2.0` et l'étiquette git `v0.2.0`. Les extensions exigent `>= 0.2.0 & < 0.3.0`. L'état actuel porte `(version 0.1.0)` ; il n'est pas étiqueté.

**Ce que la séparation demande.**

| Travail | Dépôt | Lot |
|---|---|---|
| `(version …)` dans `dune-project`, correction de `source` et de `homepage` (`ocaml_wkf` → `wkf`, le nom du dépôt réel) | `wkf` | fait au 16 décembre 2026 (version 0.1.0) |
| `CHANGES.md` : une rubrique par version, avec ruptures et gestes (EXG-EXP-006 de [R2]) | `wkf` | F0 |
| version `0.2.0~fN` à chaque lot, `0.2.0` et l'étiquette `v0.2.0` à la fermeture du crochet | `wkf` | F0 à F4 |
| dépôt nouveau : `dune-project` avec un stanza `(package …)` par paquet, `.opam` engendrés, licence, journal, `check_separation.sh` | extensions | F3 |
| un répertoire par paquet, avec son `dune`, ses tests et son `README.md` (ligne d'épinglage comprise) | extensions | F3, F4, F6 |
| bornes de `wkf` dans les `depends` des trois paquets, `(= :version)` entre extensions | extensions | F3 |
| le schéma de `wkf-pg` installé dans `share/wkf-pg` | extensions, `wkf-pg/dune` (stanza `install`) | F3 |
| `test/distribution/installer.sh` et le fichier `WKF_COMMIT` qu'il lit | extensions | F3 |

**Exigences.**

**EXG-DIST-001** — Chaque paquet DOIT s'installer seul dans un switch opam vierge, par épinglage sur un commit poussé, sans installer les paquets dont il ne dépend pas.
**Justification** : EXG-EXP-002 de [R2] l'exige ; sans cette preuve, un `depends` incomplet ne se voit que chez l'hôte.
**Critère d'acceptation** : dans le dépôt `wkf`, `test/distribution/installer.sh` installe `wkf` en conteneur vierge et constate qu'aucun paquet d'extension ni `caqti` n'est installé ; dans le dépôt des extensions, le même script épingle `wkf` au commit du fichier `WKF_COMMIT`, puis installe `wkf-flow`, `wkf-pg` et `wkf-llm` chacun dans son conteneur, et pour `wkf-flow` et `wkf-llm` constate l'absence de `caqti` ; la sortie liste les paquets installés par ordre.

**EXG-DIST-002** — Les dépendances d'un paquet d'extension envers `wkf` DOIVENT s'écrire avec une borne basse et une borne haute (`>= X.Y.Z & < X.(Y+1).0`) ; celles envers un autre paquet du même dépôt, `(= :version)`.
**Justification** : mesuré (§7.6) : avec les deux bornes, opam refuse un cœur plus ancien, plus récent ou sans numéro (installé en `dev`) ; une borne basse seule laisserait passer ce dernier. Entre deux dépôts, `(= :version)` n'existe pas.
**Critère d'acceptation** : le `.opam` engendré de chaque paquet porte `"wkf" {>= "0.2.0" & < "0.3.0"}` ; un test de `installer.sh` épingle un faux cœur en 0.1.0, en 0.3.0 et sans version, et constate le refus des trois.

**EXG-DIST-003** — Le `dune-project` de `wkf` DOIT porter `(version X.Y.Z)` à chaque commit qu'un hôte ou une extension peut épingler, élevé selon la règle de numérotation de §7.6, et le commit qui livre une version DOIT porter l'étiquette `v<version>`.
**Justification** : sans numéro, le cœur s'installe en `dev` et les bornes d'EXG-DIST-002 ne protègent plus ; sans étiquette, rien ne rattache un numéro à un commit.
**Critère d'acceptation** : `grep '^version:' wkf.opam` rend le numéro de `dune-project` ; `git describe --exact-match` sur le commit d'une version rend `v<version>` ; `CHANGES.md` a une rubrique pour chaque numéro.

**EXG-DIST-004** — Chaque paquet qui fournit du SQL DOIT l'installer dans `share/<paquet>/`, avec l'empreinte de son contenu dans l'en-tête, et l'hôte qui le recopie DOIT y reporter cette empreinte.
**Justification** : c'est le mécanisme de `schema/wkf.sql` au commit `c64eb51` ; le généraliser évite qu'une copie diverge sans bruit.
**Critère d'acceptation** : pour `wkf` et `wkf-pg`, `sha1sum` du fichier installé égale l'empreinte de l'en-tête.

**EXG-DIST-005** — Un changement du contrat du cœur DOIT être poussé et numéroté dans `wkf` avant le commit du dépôt des extensions qui le consomme, et ce commit DOIT élever le fichier `WKF_COMMIT` au commit du cœur qui le porte.
**Justification** : deux dépôts n'ont pas de commit commun ; l'ordre de publication et le fichier `WKF_COMMIT` sont ce qui tient lieu de commit atomique. Sans eux, un commit des extensions peut ne compiler contre aucun commit du cœur.
**Critère d'acceptation** : `dune build @all @runtest` du dépôt des extensions, sur un switch où `wkf` est épinglé au commit de `WKF_COMMIT`, passe à chaque commit de la branche (`git rebase --exec` sur la série).

**EXG-DIST-006** — Un hôte DOIT épingler chaque dépôt sur un commit, et tous les paquets qu'il emploie d'un même dépôt sur le même commit.
**Justification** : mesuré (§7.6) : épingler un seul paquet d'un dépôt à trois `.opam` est possible, et laisse les deux autres à leur état antérieur ; `(= :version)` ne distingue pas deux commits de même numéro.
**Critère d'acceptation** : la ligne d'épinglage de [R5] ne contient qu'une variable de commit par dépôt ; `tests-wkf.sh` de l'hôte constate que le commit installé de chaque paquet est celui de la variable de son dépôt (`opam show --field=pin <paquet>`).

**Développement local.** Les deux dépôts s'épinglent par `opam pin add --kind=path` ; les numéros de version sont lus dans les fichiers de l'arbre de travail, et un pin ne suit pas les modifications (`opam reinstall` après chacune). Le dépôt des extensions exige un `wkf` installé dans la série de ses bornes : tant que `0.2.0~f2` n'est pas fermé en `0.2.0`, les extensions ne se construisent pas, ce qui est voulu (EXG-DIST-005).

**Dépôt opam.** Ni cette disposition ni un dépôt par paquet ne l'exigent : le pin suffit. Un dépôt opam (`opam-repository` ou un dépôt à soi) n'apporterait que la résolution par nom et par version, sans pin ; il ne devient utile que si un tiers installe un de ces paquets (PO-R3).

## 8. Non-régression et retour arrière

### 8.1 Témoins du commit `c64eb51`

**EXG-NREG-001** — Avant la première ligne du lot F0, le dépôt DOIT recevoir `test/temoins/`, avec un corpus de scénarios, un programme de capture et les témoins capturés au commit `c64eb51`.
**Justification** : une comparaison avec ce que faisait le moteur ne se reconstruit pas après coup ; elle se capture avant d'y toucher.
**Critère d'acceptation** : `test/temoins/attendus/` versionné dans un commit antérieur au premier commit du lot F0 ; `travaux.log` consigne le commit de capture, le nombre de scénarios et l'empreinte du répertoire.

Le corpus comprend :

- les graphes des deux programmes d'exemple (`example/demo.ml`, `example/cut.ml`), écrits en JSON ;
- un graphe par refus et par avertissement de `Loaded` au commit `c64eb51` (12 refus, 4 avertissements), et un graphe par cas du tableau de [R1] §2.2 bis ;
- 500 graphes acycliques engendrés une fois, avec une graine consignée, de 1 à 20 nœuds et de plafond 1 à 30, mêlant arêtes, routes, branches de repli, `continue`, nœuds terminaux et nœuds ouverts ; les fichiers engendrés sont versionnés, le générateur aussi ;
- pour chaque graphe, trois scénarios : traversée complète, coupure à la k-ième écriture de point de reprise suivie d'une reprise (k tiré une fois et consigné), suspension quand un nœud le permet.

Un seul handler de test, `scripted`, sert à tous : sa configuration liste la sortie à rendre à chaque visite, ou l'exception à lever. Aucun aléa ne subsiste à l'exécution.

Le programme de capture n'emploie que des fonctions présentes et de même signature aux deux commits : `Graph.of_json_string`, `Loaded.of_graph`, `string_of_error`, `string_of_warning`, `Cost.from_start`, `Cost.table`, `Cost.steps_from`, `Cost.open_nodes`, `Cost.check_price` suivi de `string_of_verdict`, `Dot.of_loaded`, `Engine.run` et `Engine.resume` avec `on_event` et `checkpoint`, `Event.level`, `Event.to_string`, `State.to_json_string`, `Engine.string_of_outcome`, `Trail.to_json`. Il compile donc au commit `c64eb51` (où il produit les témoins, dans un `git worktree`) et à chaque lot (où il produit les observations).

**EXG-NREG-002** — La suite Alcotest DOIT recevoir un groupe « témoins c64eb51 » qui rejoue chaque scénario, retire des observations les seules différences admises du §6.2, et compare au témoin. Un écart DOIT nommer le scénario, la composante du quintuplet et la première ligne qui diffère.
**Justification** : un écart dit « 3 scénarios diffèrent » ne se corrige pas ; un écart qui montre la ligne se corrige.
**Critère d'acceptation** : mutation volontaire (suppression du point de reprise `ready` dans `go`) : la suite échoue et nomme au moins un scénario et la ligne d'état manquante, constat consigné dans `travaux.log`.

**EXG-NREG-003** — Le corpus DEVRAIT couvrir au moins 95 % des lignes de `engine.ml`, `loaded.ml` et `cost.ml` du commit `c64eb51`, mesure par `bisect_ppx` consignée dans `travaux.log`.
**Justification** : des témoins qui ne passent pas par une branche ne la protègent pas.
**Critère d'acceptation** : rapport de couverture ; toute ligne non couverte est listée et justifiée.

### 8.2 À chaque lot du cœur

Chaque lot F0, F1, F2 et la partie cœur de F4 n'est livré que si :

1. les 68 cas du commit `c64eb51` passent sans modification de leurs assertions ; seules sont admises les retouches de syntaxe qu'impose le §7.1 (un `; _`, un cas de filtrage), chacune nommée dans le message de commit ;
2. le groupe « témoins c64eb51 » passe ;
3. les tests nouveaux du lot passent, et chacun a été vu échouer sur une mutation (EXG-EXP-004 de [R2]) ;
4. `check_separation.sh` passe ;
5. le script de schéma de §8.3 passe ;
6. le banc d'EXG-COMP-013 est consigné ;
7. `CHANGES.md` liste les ruptures du lot et leurs gestes.

### 8.3 Schéma

**EXG-NREG-004** — `test/schema/test_schema.sh` DOIT créer une base jetable, la détruire en sortie (`trap EXIT INT TERM`), et échouer en nommant la variable de connexion si PostgreSQL est inaccessible.
**Justification** : EXG-EXP-005 de [R2].
**Critère d'acceptation** : lancement sans serveur : échec, message, code non nul.

Le script :

1. applique `schema/wkf.sql` du commit `c64eb51` (`git show c64eb51:schema/wkf.sql`), insère trois graphes du corpus et deux traversées par `wkf_save_state` ;
2. relève `wkf_graph_json` de chaque graphe et `wkf_traversal_state` de chaque traversée, et le nombre de lignes de chaque table ;
3. applique deux fois le `schema/wkf.sql` du lot ;
4. relève les mêmes valeurs et exige l'égalité (EXG-COMP-008) ;
5. passe à `wkf_save_state` un état sans champ nouveau puis un état qui en porte, et exige que `wkf_traversal_state` rende un état que les lecteurs des deux commits relisent (EXG-COMP-009) ; le sens inverse se vérifie en réappliquant les fonctions du commit `c64eb51` sur le schéma nouveau ;
6. vérifie le refus d'un état raccourci (F0.9) et, à partir du lot F2, l'acceptation d'une route `loop` d'un nœud vers lui-même et le refus de la même route sans `loop`.

### 8.4 Côté hôte

La montée d'un hôte se fait lot par lot, en ne changeant que le commit épinglé, le schéma recopié et les filtrages du §7.1. Pour l'hôte de référence, [R5] fixe la procédure, les suites à lancer et les comparaisons à faire.

### 8.5 Retour arrière

Tant qu'aucun graphe n'emploie un champ nouveau, un hôte revient au commit `c64eb51` en épinglant ce commit et en réappliquant son `schema/wkf.sql` : `create or replace function` rétablit les quatre fonctions ; les colonnes ajoutées restent, nullables ou à défaut, et les fonctions anciennes les ignorent ; les états écrits par la nouvelle version se relisent (EXG-COMP-007).

**EXG-NREG-005** — `CHANGES.md` DOIT donner la requête qui dit si un retour arrière est encore sans perte : aucune ligne de `wkf_node` à `retry_max_attempts`, `timeout_ms` ou `max_visits` non nul, aucune ligne de `wkf_graph` à réglage `default_*` non nul, aucune arête ni route à `loop` vrai.
**Justification** : un binaire ancien lit le graphe par la fonction ancienne `wkf_graph_json`, qui n'émet pas les colonnes nouvelles. Un graphe à boucle est alors refusé au chargement (`Cycle`), ce qui se voit ; un graphe à `retry` se charge sans sa retentative, ce qui ne se voit pas.
**Critère d'acceptation** : la requête rend zéro ligne sur la base du script de §8.3 avant l'ajout d'un graphe nouveau, et une ligne par graphe nouveau après.

## 9. Choix de conception

**CC-R01 — Témoins figés plutôt que deux moteurs dans le même binaire.**
Options : embarquer le moteur du commit `c64eb51` dans les tests et comparer les deux en direct ; capturer une fois le comportement du commit `c64eb51` dans des fichiers. Retenu : les fichiers. Les deux moteurs partagent des types qui changent (`Event.t`, `Engine.outcome`, `State.t`) : les faire cohabiter demanderait de renommer et de dupliquer tous les modules du commit `c64eb51`, copie qu'il faudrait ensuite tenir à l'écart du code vivant. Les témoins sont des données ; ils se comparent sans limite de durée et se lisent dans une revue.

**CC-R02 — Un module de règles pur, partagé par la marche et par `State.patch`.**
Options : extraire le routage dans une fonction de `engine.ml` exposée à `State` ; un module à part sans Lwt. Retenu : le module à part (`Rules`). EXG-FON-010 interdit la seconde implémentation du routage ; un module pur se teste cas par cas sur le tableau de [R1] §2.2 bis, sans marche ni point de reprise.

**CC-R03 — Colonnes typées pour la politique de retentative.**
Options : une colonne `jsonb` validée par le lecteur atdgen au chargement ; des colonnes typées avec contraintes. Retenu : les colonnes. Un `jsonb` mal formé se découvre au démarrage du service ; une contrainte le refuse au moment de l'écriture, ce qui est la règle de [R1] pour `on_failure` et `max_cost`.

**CC-R04 — Aucun point de reprise entre deux tentatives.**
Options : un état `running` par tentative, portant son numéro ; un seul, avant la première. Retenu : un seul. Le numéro de tentative ne sert à la reprise que si l'on veut continuer le compte après une coupure, ce que rien ne demande : une coupure fait déjà rejouer un nœud `rerun` depuis le début, et ce rejeu sort de la borne au commit `c64eb51` comme après. Un état par tentative ajouterait des écritures sans rien rendre reprenable de plus. En conséquence, la colonne `attempt` de `wkf_checkpoint` disparaît d'EXG-FON-102 (§13).

**CC-R05 — La visite refusée par `max_visits` compte et laisse une étape.**
Options : refuser sans compter de visite ni d'étape ; compter la visite et laisser une étape d'échec. Retenu : compter et laisser une étape. Le plafond de nœuds compte les frontières franchies, et la visite refusée en est une ; une étape d'échec rend le refus lisible dans la trace, comme tout échec de nœud ([R1] §3.3). Le pire parcours d'une boucle à `max_visits` N sur l'un de ses nœuds compte donc la visite refusée ; le plafond se dimensionne en conséquence.

**CC-R06 — Une émission après le retour du nœud est une erreur.**
Options : la délivrer après `Node_finished` ; l'ignorer ; lever une exception. Retenu : l'exception. La délivrer casserait l'ordre d'EXG-FON-002 ; l'ignorer serait une perte silencieuse.

**CC-R07 — Les références entre graphes se résolvent dans `wkf-flow`.**
Options : un type d'erreur `Graph_reference_cycle` dans `Loaded.error` ([R2] §11, version 0.1) ; un catalogue dans `wkf-flow`. Retenu : le catalogue. `Loaded.of_graph` ne voit qu'un graphe à la fois, et le cœur ne sait pas quel champ d'une configuration nomme un graphe ; seul le handler composite le sait, par `references`. Le cœur offre le crochet (`BOUNDED`, `?bound_of`) et refuse une référence inconnue ; le cycle se constate là où l'on charge plusieurs graphes.

**CC-R08 — Le schéma de `wkf-pg` dans son propre fichier.**
Options : tout dans `schema/wkf.sql` ; un fichier par paquet. Retenu : un fichier par paquet. Un hôte qui n'emploie pas `wkf-pg` ne reçoit ni ses tables ni ses colonnes de filiation, et le différentiel de son schéma se réduit aux colonnes du cœur.

**CC-R09 — Empreinte sur une écriture canonique.**
Options : MD5 du texte stocké ; MD5 de l'écriture atdgen ; MD5 de l'écriture atdgen à configurations triées. Retenu : la troisième. Le texte stocké dépend du stockage (`jsonb` normalise l'ordre des clés, un fichier non) ; l'écriture atdgen fixe l'ordre des champs du graphe mais pas celui des clés d'une configuration, qui est un `json` abstrait.

**CC-R10 — Le rejeu passe par une branche, jamais par la même traversée.**
Options : permettre à `wkf_save_state` de tronquer les étapes au-delà de la trace reçue ; refuser une trace raccourcie. Retenu : le refus (F0.9). Tronquer effacerait la trace de ce qui s'est passé, que [R2] EXG-FON-107 protège ; le rejeu ouvre une traversée nouvelle par `Fork.open_`.

**CC-R11 — Deux dépôts : le cœur seul, les trois extensions ensemble.**
Options : (A) un dépôt, quatre paquets ; (B) quatre dépôts ; (C) deux dépôts, `wkf` seul et un dépôt pour `wkf-flow`, `wkf-pg` et `wkf-llm` ; (D) C et un dépôt opam. Retenu : C. La séparation en **paquets** est nécessaire : sans elle, l'hôte qui n'a pas de base recevrait `caqti`, et celui qui n'appelle pas de modèle recevrait les messages (CC-01 de [R2]). A a été retenue puis écartée le 16 décembre 2026 : `wkf` est un projet indépendant, un moteur de graphes sans stockage ni domaine dont `check_separation.sh` fait un engagement, et y loger un moteur de graphes à état et une couche de messages de modèle change ce qu'il est. B sépare ce qui évolue ensemble : `wkf-pg` et `wkf-llm` dépendent tous deux de `wkf-flow`, et un changement de ses signatures touche les deux dans le même commit ; B n'a de sens que le jour où un tiers veut l'un sans l'autre (PO-R3). D ajoute un dépôt opam à tenir pour résoudre ce que le pin résout déjà.
Ce que C coûte : un commit atomique entre cœur et extensions n'existe plus. Le contrat que les extensions demandent au cœur est une liste finie (§7.5, §7.1) ; il se publie en numéro de version, avec bornes (EXG-DIST-002, 003), et l'ordre de publication est fixé (EXG-DIST-005). Le passage de C à B se fait par `git subtree split` d'un répertoire, qui conserve l'historique, et ne casse pas l'hôte dont les noms de paquets ne changent pas.

**CC-R12 — Des numéros de version réels, avec bornes des deux côtés.**
Options : épingler par commit seul, sans numéro ; numéro et borne basse ; numéro et deux bornes. Retenu : numéro et deux bornes. Sans numéro, le cœur s'installe en `dev` et toute contrainte de version est vide de sens ; avec une borne basse seule, un cœur sans numéro passerait, opam classant `dev` au-dessus de tout nombre (§7.6). L'hôte continue d'épingler par commit, jamais par étiquette ni par branche ([R5]) : le numéro garde la cohérence des paquets entre eux, le commit garde ce qui a été vérifié.

## 10. Hypothèses et dépendances

- **H-R1** : le comportement d'atdgen décrit en [R4] (omission des valeurs par défaut, champs inconnus ignorés) vaut pour toute la série 2 ; il est vérifié par EXG-COMP-001 et EXG-COMP-007 à chaque lot, pas supposé.
- **H-R2** : `Lwt.with_value` rétablit la valeur d'une clé dans chaque rappel créé dans sa portée, et une portée intérieure masque l'extérieure ; une traversée fille jouée dans un handler a donc ses propres informations d'exécution.
- **H-R3** : `jsonb` rend, pour un même contenu, le même texte ; `wkf_graph_json` est donc stable d'un appel à l'autre (vérifié par l'étape 4 de §8.3).
- **H-R5** : le comportement d'opam mesuré en §7.6 (opam 2.5.0) est celui de l'image de construction de l'hôte (`ocaml/opam:ubuntu-24.04-ocaml-5.3`) ; la version d'opam de cette image n'est pas relevée. `installer.sh` (EXG-DIST-001) le contrôle au lot F3, avant tout autre travail sur `wkf-flow`.
- **H-R4** : la capture des témoins au commit `c64eb51` se fait sur la machine de développement, avec les versions de [R2] §5.1 ; la comparaison ne dépend pas de la version d'OCaml, les observations étant des textes.

## 11. Risques

| Id | Description | Probabilité | Impact | Réduction |
|---|---|---|---|---|
| RQ-R1 | Le corpus ne passe pas par une branche que la réalisation modifie | moyenne | régression non vue | EXG-NREG-003 ; graphes engendrés en nombre |
| RQ-R2 | Un handler non annulable dépasse son délai et continue en arrière-plan sur la connexion que partagent ses points de reprise | forte chez un hôte qui partage une connexion | erreur « Invalid concurrent usage » de caqti, citée en [R2] §3, et traversée interrompue | README et `CHANGES.md` : ne pas déclarer `timeout_ms` sur un nœud qui emploie la connexion de la traversée ; H-05 de [R2] |
| RQ-R3 | Un handler échoue à l'intérieur d'une transaction de l'hôte ; PostgreSQL refuse ensuite toute requête de cette transaction | moyenne | tentatives toutes en échec, avec le même message | `CHANGES.md` : la retentative ne convient qu'à un handler dont l'échec ne laisse pas une transaction partagée avortée |
| RQ-R4 | Retour arrière après l'adoption de `retry` | faible | retentative perdue sans erreur | EXG-NREG-005 |
| RQ-R5 | Un hôte construit littéralement `Trail.step`, `State.t` ou un enregistrement de `Definition` | moyenne pour du code de test | rupture de source | §7.1 ; geste dans `CHANGES.md` |
| RQ-R6 | Le surcoût de la clé Lwt et du compte de visites se mesure mal sur des handlers immédiats | faible | chiffre bruité | banc de 10 000 traversées, médiane |
| RQ-R7 | Un contrat du cœur change sans élévation du numéro, ou deux commits portent le même numéro | moyenne | une extension compile contre un cœur qu'elle ne connaît pas : `Library … not found` ou, pire, comportement mixte | EXG-DIST-003 et 005 ; `WKF_COMMIT` ; `rebase --exec` à chaque commit des extensions |

## 12. Points ouverts

| Id | Question | Responsable de la décision |
|---|---|---|
| PO-R1 | `bisect_ppx` comme dépendance de test (`:with-test`) pour EXG-NREG-003, ou mesure ponctuelle hors `dune-project` | P.-A. Voye |
| PO-R3 | Un tiers installera-t-il un jour `wkf-flow`, `wkf-pg` ou `wkf-llm` sans les autres, ou voudra-t-il un rythme de publication distinct : si oui, un dépôt par paquet (option B de CC-R11) ; si un tiers installe l'un des paquets, publication sur un dépôt opam | P.-A. Voye |
| PO-R4 | Nom du dépôt des extensions (à fixer avant le lot F3) | P.-A. Voye |
| PO-R5 | Lieu des specs : elles restent dans le dépôt `wkf` tant que le dépôt des extensions n'existe pas ; ensuite, `SPEC-flow.md` §6.4 à §6.7 et la part de `SPEC-flow-realisation.md` qui concerne les extensions partent-elles dans le second dépôt | P.-A. Voye |

## 13. Amendements portés dans [R2] versions 0.2 et 0.3

- §5.2 : les chiffres de l'hôte de référence, relevés le 15 décembre 2026 (douze graphes actifs sur treize) ;
- EXG-FON-019 : la visite refusée compte dans `visited` et laisse une étape d'échec (CC-R05) ;
- EXG-FON-102 : la colonne `attempt` de `wkf_checkpoint` est retirée (CC-R04) ;
- EXG-FON-206 et §11 : `Graph_reference_cycle` relève du catalogue de `wkf-flow`, le cœur reçoit `Unknown_graph_reference` (CC-R07) ;
- §3 : ce document y est référencé ;
- CC-01 : deux dépôts au lieu d'un (CC-R11, version 0.3) ; EXG-EXP-002 : prouvé par EXG-DIST-001 ; EXG-EXP-003 : un script par dépôt, chacun couvrant ses répertoires.

## 14. Historique des révisions

| Version | Date | Auteur | Nature |
|---|---|---|---|
| 0.1 | 2026-12-15 | P.-A. Voye (rédaction assistée) | rédaction initiale, d'après [R2] 0.1 et le code au commit `c64eb51` |
| 0.2 | 2026-12-15 | P.-A. Voye (rédaction assistée) | §7.6 distribution (dépôts, paquets opam, épinglage, variante de dépôts séparés), EXG-DIST-001 à 005, CC-R11, H-R5, RQ-R7, PO-R3 |
| 0.3 | 2026-12-16 | P.-A. Voye (rédaction assistée) | disposition en deux dépôts (CC-R11 réécrit, CC-R12), §7.6 réécrit d'après des mesures opam, EXG-DIST-001 à 006 (bornes de version, numérotation du cœur, ordre de publication, `WKF_COMMIT`), H-R5 réduite, RQ-R7 reformulé, PO-R2 tranché, PO-R3 reformulé, PO-R4 et PO-R5 ajoutés ; `(version 0.1.0)` et correction de `source` dans `dune-project` |
