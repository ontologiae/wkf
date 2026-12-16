# wkf-flow : persistance, flux, composition et agents au-dessus de wkf — spécification

> **Statut au 16 décembre 2026 : lots F0 à F6 livrés** (cœur 0.2.1, extensions `wkf-flow`, `wkf-pg`, `wkf-llm` 0.1.0 dans le dépôt local `wkf-extensions`) ; F7 non engagé (PO-06). Version 0.4. La réalisation module par module et la non-régression sont dans `SPEC-flow-realisation.md` ([R6]).

## 1. Objet du document

Ce document spécifie les ajouts au moteur `wkf` et les trois paquets qui s'appuient sur lui (`wkf-pg`, `wkf-flow`, `wkf-llm`) pour offrir les fonctions qu'un cadriciel d'orchestration d'agents comme LangGraph met à disposition : historique et reprise des traversées, rejeu depuis un état antérieur, interruption avec réponse typée, flux d'événements pendant l'exécution, retentative et délai par nœud, boucles, parallélisme, sous-graphes, mémoire longue, messages et outils de modèle de langage.

Il fixe pour chaque fonction l'endroit où elle s'implémente (cœur ou paquet), son contrat et son critère de recette. Il ne remplace pas [R1], qu'il amende sur les points listés au §12.

## 2. Périmètre

### 2.1 Couvert

- les ajouts au paquet `wkf` qui modifient la marche d'une traversée (§6.1 à §6.3) ;
- le paquet `wkf-pg` : stockage PostgreSQL des graphes, des points de reprise, des fils, des réponses d'interruption et de la mémoire longue (§6.4) ;
- le paquet `wkf-flow` : exécution enveloppée, nœuds composites, interruptions, vue d'état, flux, tests (§6.5) ;
- le paquet `wkf-llm` : messages, outils, boucle d'agent, intercepteurs (§6.6) ;
- le paquet optionnel de cache (§6.7) ;
- les ruptures de compatibilité pour un hôte qui emploie `wkf` au commit `c64eb51` (§11).

### 2.2 Hors périmètre

- un exécuteur à super-étapes parallèles sur le modèle de Pregel (canaux, super-étapes transactionnelles, écritures en attente) : le parallélisme est obtenu autrement (§7, CC-02) ;
- l'API fonctionnelle de LangGraph (`@entrypoint`, `@task`, rejeu positionnel) ;
- les modes de durabilité `exit` et `async` : seul le mode synchrone existe (CC-07) ;
- un serveur d'exécution, un fichier de déploiement à la manière de `langgraph.json`, une interface de type Studio ;
- une liaison à un fournisseur de modèle de langage : `wkf-llm` définit une signature, l'hôte l'implémente ;
- le chiffrement des points de reprise au repos : l'hôte retire le contexte avant écriture s'il le juge sensible ([R1] §8.5), et le chiffrement de la base relève de son exploitation ;
- tout ce qui touche à un domaine applicatif : la règle de séparation de [R1] (« Ce document ne nomme jamais… ») vaut pour ce document et pour les quatre paquets, dans leurs deux dépôts.

## 3. Documents de référence

- [R1] `SPEC-workflow.md`, dépôt `wkf`, commit `c64eb51` (7 novembre 2026).
- [R2] Documentation LangGraph Python OSS, `https://docs.langchain.com/oss/python/langgraph/`, consultée le 14 décembre 2026. Pages lues : `overview`, `graph-api`, `graph-api-nodes`, `graph-api-control-flow`, `graph-api-send-command`, `graph-api-state`, `graph-api-visualize`, `use-graph-api`, `fault-tolerance`, `pregel`, `persistence`, `checkpointers` (deux tiers en intégral), `use-time-travel`, `stores`, `add-memory` (partiel), `interrupts`, `streaming`, `functional-api`, `use-subgraphs`, `backward-compatibility`, `workflows-agents`, `thinking-in-graph-api`, `test`, `application-structure`, `local-server` ; LangChain : `agents` (60 % en intégral), `messages`, `short-term-memory`, `middleware/custom`, `multi-agent`, `multi-agent/handoffs`, `concepts/memory` ; LangSmith : `trace-with-langgraph`. Non lues : les pages de référence API (`reference.langchain.com`), Studio, déploiement, intercepteurs intégrés.
- [R3] caqti 2.2.4, `caqti-driver-postgresql/lib/caqti_driver_postgresql.ml`, l. 865-866 : une seconde requête lancée sur une connexion occupée lève `Invalid concurrent usage of PostgreSQL connection detected.`.
- [R4] PostgreSQL 18.7, version de l'environnement de recette.
- [R5] RFC 2119, *Key words for use in RFCs to Indicate Requirement Levels*, transposée au §3.1.
- [R6] `SPEC-flow-realisation.md`, dépôt `wkf`, version 0.3 du 16 décembre 2026 : conception détaillée, exigences de compatibilité, témoins et retour arrière.

### 3.1 Vocabulaire normatif

| Terme | Sens |
|---|---|
| DOIT / NE DOIT PAS | exigence obligatoire |
| DEVRAIT / NE DEVRAIT PAS | recommandation ; toute dérogation est justifiée par écrit |
| PEUT | option laissée à l'appréciation de l'implémenteur |

## 4. Terminologie

Les termes de [R1] §12.2 (graphe, nœud, arête, route, traversée, handler, trace, point de reprise, prix, plafond de nœuds) gardent leur sens. Les identifiants sont en anglais ([R1] §12.2), la prose en français.

**Borne** : majorant du coût d'une traversée, calculé avant toute exécution à partir des seules déclarations du graphe. Une borne est **exacte** quand elle est atteinte par au moins un parcours admis, **grossière** quand elle majore sans être atteinte.

**Cycle déclaré** : cycle du graphe dont au moins une arête ou une route porte la marque `loop`. Un cycle non déclaré reste un refus au chargement.

**Visite** : une exécution d'un nœud au cours d'une traversée. Une retentative n'est pas une nouvelle visite.

**Nœud composite** : nœud dont le handler joue lui-même une ou plusieurs traversées d'autres graphes (sous-graphe, éventail).

**Traversée fille** : traversée lancée par un nœud composite. Elle est identifiée par le quadruplet (traversée parente, nœud, rang de visite, rang de branche).

**Espace de noms** (`ns`) : chemin qui situe une traversée fille dans sa parente, de la forme `noeud:id/noeud:id`.

**Éventail** (fan-out) : nœud composite qui joue la même traversée fille sur une liste d'éléments, en parallèle borné, puis réunit les traces dans l'ordre des éléments.

**Fil** (thread) : suite ordonnée de traversées rattachées à un même identifiant, dont l'état cumulé sert de mémoire courte.

**Interruption** : arrêt demandé par un nœud en attente d'une réponse extérieure, avec une charge utile et un identifiant. Elle prend deux formes : la **suspension** (`suspend`, [R1] §8.7), qui arrête la traversée avant le nœud suivant, et l'**attente** (`await`, §6.1), qui l'arrête sur le nœud courant, qui sera rejoué.

**Émission** : valeur JSON publiée par un handler pendant son exécution, hors de sa sortie.

**Vue d'état** : valeur typée obtenue en repliant, dans l'ordre de la trace, les mises à jour publiées par les nœuds au moyen d'un réducteur.

**Drain** : arrêt demandé par l'hôte, effectif à la prochaine frontière de nœud, qui laisse la traversée reprenable.

## 5. Contexte et existant

### 5.1 Le moteur au commit `c64eb51`

Mesuré le 14 décembre 2026 sur le dépôt local :

- `lib/` compte 1 966 lignes (`.ml`, `.mli`, `.atd`), dont 305 pour `engine.ml` ;
- dépendances : `lwt`, `yojson`, `atdgen-runtime`, `ocamlgraph` (2.2.0 installé), `alcotest` en test ; versions installées : OCaml 5.3.0, Lwt 5.9.2, Yojson 2.2.2, atdgen 2.16.0, dune 3.22.1 ;
- un nœud au plus est en vol à un instant donné ; deux points de reprise par nœud (`running` avant, `ready` après), toujours attendus ;
- cinq champs de sortie réservés : `next`, `price`, `failure`, `suspend` (le §2.3 de [R1] n'en liste que trois : il est en retard sur le code) ;
- `Event.Node_finished` ne porte pas la sortie du nœud ; `State.t` ne porte aucune empreinte du graphe ;
- le chargement refuse tout cycle en nommant ses nœuds (`Loaded.Cycle`) ; `Cost.check_price` rend `Unbounded` dès qu'un nœud atteignable route sans déclarer ses routes ;
- le schéma `schema/wkf.sql` réécrit une ligne de `wkf_traversal` à chaque point de reprise et ajoute une ligne par nœud visité dans `wkf_traversal_step` ; la vue `wkf_resumable` liste les traversées `running` et `ready`.

### 5.2 L'hôte de référence

Patagonia emploie `wkf` depuis octobre 2026. Relevé le 15 décembre 2026 sur sa base de développement : treize graphes, dont douze actifs, tous à `node_budget` 8 ; huit handlers de domaine, plus celui d'essai ; `Engine.resume` n'est appelé nulle part, et la vue `wkf_resumable` n'a aucun lecteur ; aucun appel de modèle n'est servi en flux ; la retentative des appels de modèle vit dans un handler et dans une tâche planifiée ; le même nœud de classement est recopié dans plusieurs graphes faute de sous-graphe. Les handlers reçoivent leur connexion par une clé Lwt, une seule par traversée.

### 5.3 Correspondance avec LangGraph

| LangGraph [R2] | Ici | Où |
|---|---|---|
| `StateGraph`, nœuds, arêtes | graphe en base, handlers enregistrés | existant |
| `add_conditional_edges`, `Command(goto)` | champ `next` et routes déclarées | existant |
| `Command(update)`, reducers, canaux | vue d'état repliée sur la trace | `wkf-flow`, §6.5.5 |
| cycles, `recursion_limit` | cycles déclarés, `node_budget`, `max_visits` | cœur, §6.3 |
| `RemainingSteps` | `Wkf.Run.info` | cœur, §6.1 |
| `Send`, orchestrateur-ouvriers | éventail | `wkf-flow`, §6.5.3 |
| sous-graphe, `Command.PARENT` | nœud `Subgraph`, champ `parent_next` | `wkf-flow`, §6.5.2 |
| `RetryPolicy`, `timeout`, `error_handler` | `retry`, `timeout_ms`, `on_failure: divert` | cœur, §6.2 |
| `set_node_defaults` | `defaults` du graphe | cœur, §6.2 |
| `RunControl.request_drain` | `Control.request_drain` | cœur, §6.1 |
| checkpointer, `thread_id` | `CHECKPOINTER`, fil | `wkf-flow`, `wkf-pg` |
| `get_state_history`, `update_state(as_node)`, fork | historique, `State.patch`, `State.rewind`, `Fork` | cœur et `wkf-pg` |
| `interrupt()`, `Command(resume)`, `response_schema` | `suspend`, `await`, réponses validées | cœur et `wkf-flow`, §6.5.4 |
| `stream_mode` | `Stream` | `wkf-flow`, §6.5.6 |
| `BaseStore` | `STORE` | `wkf-flow`, `wkf-pg` |
| `CachePolicy` | `Cache.wrap` | §6.7 |
| messages, `add_messages`, `ToolNode`, `create_agent`, middleware | `wkf-llm` | §6.6 |
| `draw_mermaid` | `Wkf.Dot` | existant |

## 6. Exigences

Les exigences sont numérotées par paquet : `EXG-FON-0xx` pour le cœur, `1xx` pour `wkf-pg`, `2xx` pour `wkf-flow`, `3xx` pour `wkf-llm`, `4xx` pour le cache. Les exigences non fonctionnelles suivent au §6.8.

### 6.1 Cœur : observer, arrêter, rejouer

**EXG-FON-001** — `Event.Node_finished` DOIT porter la sortie complète du nœud, champs réservés compris.
**Justification** : c'est le mode `updates` de [R2] ; sans ce champ, un hôte doit relire la trace pour savoir ce qu'un nœud a rendu.
**Critère d'acceptation** : un test traverse un graphe de trois nœuds et compare les sorties reçues par `on_event` aux sorties de la trace, élément par élément.

**EXG-FON-002** — Le cœur DOIT fournir `Wkf.Run.emit : Yojson.Safe.t -> unit`. Appelée pendant l'exécution d'un handler, elle produit l'événement `Node_emitted { node; visit; payload }`, délivré avant le `Node_finished` du même nœud, dans l'ordre des appels.
**Justification** : flux de jetons et mode `custom` de [R2], sans modifier la signature `HANDLER`, ce qui épargne tous les handlers existants.
**Critère d'acceptation** : un handler émet 1 000 valeurs numérotées ; le test vérifie leur nombre, leur ordre, et leur position avant `Node_finished`.

**EXG-FON-003** — Un appel à `Wkf.Run.emit` hors d'une traversée DOIT lever une exception dont le message nomme la fonction et dit qu'aucune traversée n'est en cours.
**Justification** : une émission perdue en silence ressemble à un flux vide.
**Critère d'acceptation** : test unitaire sur le message de l'exception.

**EXG-FON-004** — Le cœur DOIT fournir `Wkf.Run.info : unit -> info option`, où `info` porte le nom du graphe, le nœud courant, son rang de visite, le nombre de nœuds visités, le plafond de nœuds et le numéro de tentative.
**Justification** : équivalent de `RemainingSteps` et de `execution_info` de [R2] ; un nœud peut sortir proprement d'une boucle avant d'atteindre le plafond.
**Critère d'acceptation** : un nœud de boucle lit `visited` et `budget` et route vers la sortie quand il reste deux visites ; la traversée aboutit au lieu d'être interrompue.

**EXG-FON-005** — `Engine.run` et `Engine.resume` DOIVENT accepter un `?control` sur lequel l'hôte appelle `Control.request_drain c reason`. La demande prend effet à la frontière suivante : le nœud en vol termine, le point de reprise `ready` est écrit sur le nœud suivant, et l'issue rendue est `Drained { trail; node; reason; price }`.
**Justification** : un service qui s'arrête pour un déploiement ne doit pas laisser de nœud en vol, dont la reprise serait un échec réputé (`on_resume: fail`).
**Critère d'acceptation** : un handler lent ; la demande de drain arrive pendant son exécution ; le test vérifie qu'il termine, que l'état écrit est `ready` sur le nœud suivant, et qu'un `resume` aboutit sans rejouer le premier nœud.

**EXG-FON-005 bis** — Un nœud qui rend `await` (EXG-FON-006) alors qu'un drain est demandé DOIT drainer la traversée devant ce nœud : point de reprise `ready` sur ce nœud, sans étape, visite non comptée, issue `Drained`. Sa reprise rejoue le nœud, qui redemande ce qu'il attend.
**Justification** : un drain arrête aussi la fille qu'attend un nœud composite (EXG-FON-201, 205) ; laissée `suspended`, la racine attendrait une réponse que personne ne donne, hors de vue de la reprise au démarrage, qui ne lit que `running` et `ready` (EXG-FON-106). Constaté par le vérificateur le 16 décembre 2026 sur le cœur 0.2.0, corrigé en 0.2.1.
**Critère d'acceptation** : un nœud `rerun` demande le drain puis rend `await` ; l'issue est `Drained` sur ce nœud, l'état `ready`, et la reprise aboutit en rejouant le nœud une fois (cœur) ; une racine dont la fille de `Subgraph` ou de `Fanout` est drainée est listée par `Recovery.scan` (`wkf-pg`).

**EXG-FON-006** — Un nœud DOIT pouvoir rendre le champ réservé `await` (une raison) avec une charge utile `pending`. La traversée s'arrête alors **sur ce nœud** : aucune étape n'est ajoutée à la trace, le point de reprise est `suspended` sur ce nœud avec `pending`, l'issue est `Suspended` avec ce `pending`, et une reprise rejoue le nœud depuis son début sans compter de nouvelle visite.
**Justification** : un nœud composite dont une fille attend une réponse n'a pas fini son travail ; `suspend` ([R1] §8.7) ne convient pas, car il tient le travail du nœud pour fait.
**Critère d'acceptation** : un nœud rend `await` à sa première exécution et une sortie ordinaire à la seconde ; la trace finale ne contient qu'une étape pour lui et `visited` vaut le nombre de nœuds distincts parcourus.

**EXG-FON-007** — Un nœud qui rend `await` alors que son `on_resume` vaut `fail` DOIT interrompre la traversée par un motif qui nomme le nœud et l'exigence `on_resume: rerun`.
**Justification** : `await` rejoue le nœud ; le rejouer sans qu'il soit déclaré refaisable rouvrirait la facture double que [R1] §8.3 ferme.
**Critère d'acceptation** : test sur le motif d'interruption.

**EXG-FON-008** — `State.t` DOIT porter `graph_digest`, empreinte du graphe chargé, calculée sur sa sérialisation ATD. `State.check` DOIT refuser la reprise d'un état dont l'empreinte diffère de celle du graphe, par un refus `Graph_changed` qui nomme le nœud de reprise, sauf si l'appelant passe `~accept_changed:true`.
**Justification** : [R2] (`backward-compatibility`) applique le dernier graphe à tous les fils sans épinglage et en tire une liste de précautions ; un refus par défaut rend le changement visible.
**Critère d'acceptation** : un état écrit sous un graphe, la configuration d'un nœud modifiée, la reprise refusée, puis acceptée avec le drapeau ; un état sans empreinte (antérieur) est repris, avec l'événement `Resumed_without_digest`.

**EXG-FON-009** — Le cœur DOIT fournir `State.rewind : State.t -> step:int -> State.t`, qui rend l'état `ready` au nœud de l'étape `step` avec la trace des étapes antérieures, `visited` et `price` recalculés sur cette trace.
**Justification** : rejeu depuis un point antérieur, le « time travel » de [R2], à partir de la trace seule.
**Critère d'acceptation** : sur une trace de quatre étapes, `rewind ~step:2` puis `resume` rejoue exactement les nœuds 2 et 3, et le prix final égale celui d'une traversée complète.

**EXG-FON-010** — Le cœur DOIT fournir `State.patch : Loaded.t -> State.t -> as_node:string -> output:Yojson.Safe.t -> (State.t, string) result`, qui ajoute une étape attribuée à `as_node` et place l'état au successeur que la marche aurait choisi pour cette sortie. Le choix du successeur DOIT réutiliser le code de la marche, sans le dupliquer.
**Justification** : `update_state(as_node=…)` de [R2] ; une seconde implémentation du routage divergerait de la première sans que rien le signale.
**Critère d'acceptation** : un test croisé compare, pour chaque cas du tableau de [R1] §2.2 bis, le successeur choisi par `patch` à celui de la marche ; une sortie qui viole les routes déclarées rend `Error` avec le même message que la marche.

### 6.2 Cœur : retentative, délai, défauts

**EXG-FON-011** — Un nœud DOIT pouvoir déclarer `retry : { max_attempts; initial_ms; backoff; max_ms; jitter }`, avec pour défauts 500, 2,0, 128 000 et vrai. Le délai avant la tentative n + 1 vaut `min(initial_ms × backoff^(n−1), max_ms)`, multiplié par un tirage uniforme dans [0,5 ; 1] si `jitter` est vrai.
**Justification** : `RetryPolicy` de [R2], dont la formule n'est pas documentée ; elle est fixée ici.
**Critère d'acceptation** : avec une horloge injectée (EXG-FON-016), un handler qui échoue trois fois produit des attentes de 500, 1 000 et 2 000 ms sans gigue.

**EXG-FON-012** — Le chargement DOIT refuser un nœud qui déclare `retry` sans `on_resume: rerun`, par l'erreur `Retry_without_rerun` qui nomme le nœud.
**Justification** : une tentative en échec laisse la même ignorance qu'un nœud coupé en vol (l'appel est peut-être parti) ; déclarer `rerun` est l'acte qui dit que le travail peut être refait ([R1] §8.3). [R2] retente sans ce garde-fou, en « au moins une fois ».
**Critère d'acceptation** : test de chargement sur le message d'erreur.

**EXG-FON-013** — Est retentée toute erreur d'un handler (`Error`, exception, champ `failure`), sauf une sortie qui porte `failure` et `"retryable": false`. Les tentatives DOIVENT produire l'événement `Node_retry_scheduled { node; attempt; delay_ms; message }`, et l'étape finale DOIT porter le nombre de tentatives (`attempts`). Les tentatives échouées n'ajoutent pas d'étape à la trace.
**Justification** : le handler seul sait qu'un refus est définitif (une entrée invalide) ; la trace reste lisible par nom de nœud ([R1] §3.3).
**Critère d'acceptation** : un handler échoue deux fois puis réussit ; la trace a une étape avec `attempts = 3`, et deux événements de retentative ont été émis ; un handler qui rend `retryable: false` n'est pas retenté.

**EXG-FON-014** — Un nœud DOIT pouvoir déclarer `timeout_ms`. Une exécution qui le dépasse est annulée (`Lwt.cancel`) et compte comme une erreur retentable dont le message nomme le nœud et le délai.
**Justification** : un appel extérieur bloqué retient sa connexion et sa traversée sans limite.
**Critère d'acceptation** : un handler qui dort deux fois son délai est interrompu ; le message cite le délai.

**EXG-FON-015** — Un graphe DOIT pouvoir déclarer `defaults : { retry; timeout_ms }`, appliqués aux nœuds qui ne les déclarent pas. Le réglage du nœud l'emporte.
**Justification** : `set_node_defaults` de [R2] ; évite de recopier la même politique sur chaque nœud.
**Critère d'acceptation** : test de chargement sur la politique effective de chaque nœud.

**EXG-FON-016** — `Engine.run` et `Engine.resume` DOIVENT accepter `?sleep : float -> unit Lwt.t`, par défaut `Lwt_unix.sleep`, employée pour les attentes de retentative et les délais.
**Justification** : les tests de retentative ne dépendent pas de l'horloge réelle.
**Critère d'acceptation** : la suite de §6.2 s'exécute en moins d'une seconde avec une horloge simulée.

**EXG-FON-017** — `Cost` DOIT compter pour chaque nœud `max_cost × max_attempts`.
**Justification** : chaque tentative peut coûter ; une borne qui l'ignore sous-estime.
**Critère d'acceptation** : un graphe d'un nœud à `max_cost` 10 et 3 tentatives a pour borne 30.

### 6.3 Cœur : cycles déclarés et bornes

**EXG-FON-018** — Une arête ou une route DOIT pouvoir porter `loop : bool` (faux par défaut). Le chargement DOIT accepter un graphe dont le retrait des arêtes et routes marquées `loop` laisse un graphe acyclique, et DOIT refuser tout autre cycle par l'erreur `Cycle` actuelle, qui en nomme les nœuds.
**Justification** : la boucle d'agent (modèle, outils, modèle) et l'évaluateur-optimiseur de [R2] sont des cycles ; la marque garde le filet de [R1] §1 contre le cycle écrit par erreur.
**Critère d'acceptation** : trois graphes de test : un cycle marqué, accepté ; le même non marqué, refusé avec ses nœuds nommés ; un cycle qui ne passe par aucune arête marquée alors qu'un autre en a une, refusé.

**EXG-FON-019** — Un nœud DOIT pouvoir déclarer `max_visits`. La visite qui le dépasserait n'exécute pas le handler : elle est un échec du nœud, de motif `visit limit of N reached`, traité par son `on_failure`. Cette visite refusée compte dans `visited` et laisse une étape d'échec dans la trace ([R6] CC-R05).
**Justification** : une sortie propre de boucle par `divert`, et une borne plus serrée que celle du plafond global.
**Critère d'acceptation** : un nœud à `max_visits` 3 et `on_failure: divert` ; à la quatrième visite la traversée part sur la branche de repli et aboutit.

**EXG-FON-020** — `Cost` DOIT calculer la borne d'un graphe comme le maximum, sur les parcours d'au plus `node_budget` nœuds depuis le départ, de la somme des coûts (EXG-FON-017), par programmation dynamique sur (nœud, nombre de nœuds restants). Les successeurs d'un nœud sont son arête, sa branche de repli et ses routes ; un nœud qui route sans déclarer de routes a pour successeurs tous les nœuds du graphe.
**Justification** : le plafond de nœuds borne déjà toute traversée, avec ou sans cycle ; ce calcul est exact pour les parcours que la déclaration admet. Il supprime le verdict `Unbounded`, qui n'était qu'une borne inconnue faute de ce calcul.
**Critère d'acceptation** : sur un graphe acyclique dont la profondeur n'excède pas le plafond, la borne égale celle de `c64eb51` ; sur un cycle à deux nœuds de coûts 3 et 5 avec un plafond de 8, la borne vaut 32 ; un nœud ouvert donne une borne finie.

**EXG-FON-021** — Quand tous les nœuds des composantes fortement connexes non triviales déclarent `max_visits`, `Cost` DOIT calculer aussi la borne par composantes, plus long chemin du graphe condensé où une composante vaut `Σ max_visits × max_cost × max_attempts`, et retenir le minimum des deux bornes.
**Justification** : une boucle de trois tours sous un plafond de 50 aurait sinon une borne de 50 tours.
**Critère d'acceptation** : cycle de deux nœuds de coût 3 et 5, `max_visits` 2 chacun, plafond 50 : borne 16.

**EXG-FON-022** — `Cost.check_price` DOIT rendre `Within` ou `Over`, chacun accompagné de la borne et d'un drapeau `coarse` qui liste les nœuds ouverts ayant contribué à la borne.
**Justification** : la borne existe toujours (EXG-FON-020) ; ce qui varie est sa finesse, et l'hôte doit le savoir pour fixer un prix.
**Critère d'acceptation** : test sur un graphe à nœud d'entrée ouvert : verdict `Over` avec `coarse = [entrée]`.

**EXG-FON-023** — `Cost.steps_from` DOIT appliquer les mêmes règles, et ne jamais rendre plus que le plafond restant.
**Justification** : l'affichage « étape k sur au plus n » ([R1] §8.7) reste juste avec des cycles.
**Critère d'acceptation** : sur le cycle d'EXG-FON-020, `steps_from` au départ vaut 8.

**EXG-FON-024** — `Wkf.Dot` DOIT tracer les arêtes et routes `loop` d'un trait distinct et indiquer `max_visits` sous le nom du nœud.
**Justification** : un cycle invisible au dessin est un cycle que personne ne relit.
**Critère d'acceptation** : test sur le texte DOT produit.

### 6.4 Paquet `wkf-pg`

**EXG-FON-101** — `wkf-pg` DOIT charger tous les graphes actifs d'une base en une opération qui rend soit tous les graphes chargés avec leurs avertissements, soit toutes les erreurs de tous les graphes, jamais un sous-ensemble chargé.
**Justification** : démarrer sur une partie des graphes ressemble à un succès ; c'est la règle que l'hôte de référence applique déjà et qui se recopie d'un hôte à l'autre.
**Critère d'acceptation** : base de test avec deux graphes valides et un invalide : aucun graphe rendu, l'erreur nomme le graphe et le nœud fautifs.

**EXG-FON-102** — `wkf-pg` DOIT conserver l'historique des points de reprise dans une table `wkf_checkpoint (traversal_id, seq, status, node, visited, price, trail_len, reason, at)`, en ajout seul. Une ligne ne recopie ni la trace ni le contexte : l'état complet d'un point se reconstruit à partir des `trail_len` premières lignes de `wkf_traversal_step` et du contexte de `wkf_traversal`.
**Justification** : `get_state_history` de [R2] ; recopier la trace à chaque point rendrait le volume quadratique en nombre de nœuds.
**Critère d'acceptation** : pour une traversée de trois nœuds, six lignes d'historique ; l'état reconstruit au point k est égal, champ à champ, à celui que la marche avait passé au point de reprise k.

**EXG-FON-103** — L'écriture d'un point de reprise (ligne courante, étape éventuelle, ligne d'historique) DOIT se faire en une seule transaction.
**Justification** : un historique qui contredit la ligne courante n'est pas un historique.
**Critère d'acceptation** : une contrainte violée sur l'historique (injectée en test) laisse la ligne courante inchangée et interrompt la traversée ([R1] §8.4).

**EXG-FON-104** — Le point de reprise de `wkf-pg` DOIT prendre ses connexions dans un pool caqti, une par écriture, et sérialiser les écritures d'une même traversée.
**Justification** : [R3] : une connexion caqti refuse deux requêtes concurrentes ; un éventail écrit les points de reprise de plusieurs filles en même temps.
**Critère d'acceptation** : un éventail de 20 branches sur un pool de 4 connexions aboutit sans l'erreur de [R3].

**EXG-FON-105** — `wkf_traversal` DOIT recevoir les colonnes nullables `parent_id`, `parent_node`, `parent_visit`, `branch`, `thread_id`, `thread_seq`, `forked_from`, `forked_at_step` et `graph_digest`, avec une contrainte d'unicité sur (`parent_id`, `parent_node`, `parent_visit`, `branch`).
**Justification** : retrouver une fille par sa position (EXG-FON-203), un fil par son rang, une branche de rejeu par son origine.
**Critère d'acceptation** : application du schéma sur une base au schéma de `c64eb51` contenant des traversées : aucune ligne perdue, contraintes en place.

**EXG-FON-106** — `wkf-pg` DOIT fournir `Recovery.scan`, qui rend les traversées racines `running` ou `ready`, et `Recovery.resume_all`, qui pour chacune appelle une décision de l'hôte (`Resume` ou `Abandon of reason`) puis reprend ou clôt en `interrupted` avec le motif `abandoned at recovery: <raison>`. Les traversées filles ne sont jamais reprises directement.
**Justification** : seul l'hôte sait ce qu'une reprise engage ; une fille est reprise par son nœud composite (EXG-FON-203), sans quoi elle tournerait deux fois.
**Critère d'acceptation** : service coupé pendant une traversée à fille ; au redémarrage, la racine est listée, la fille ne l'est pas, et la reprise de la racine aboutit sans relancer la fille terminée.

**EXG-FON-107** — `wkf-pg` DOIT fournir `Fork.open_ ~from ~step`, qui crée une nouvelle traversée avec les étapes antérieures à `step` recopiées, l'état de `State.rewind`, `forked_from` et `forked_at_step` renseignés. La traversée d'origine NE DOIT PAS être modifiée.
**Justification** : [R2] crée une branche au lieu de revenir en arrière ; l'original reste la trace de ce qui s'est passé.
**Critère d'acceptation** : somme de contrôle des lignes de la traversée d'origine identique avant et après le rejeu.

**EXG-FON-108** — `wkf-pg` DOIT fournir une table `wkf_thread (id, created_at, meta jsonb)` et l'ouverture d'une traversée rattachée à un fil, au rang suivant du fil.
**Justification** : le fil de [R2] ; une suite de traversées est l'unité de mémoire courte.
**Critère d'acceptation** : trois traversées ouvertes sur un fil ont les rangs 1, 2, 3 ; deux ouvertures concurrentes n'obtiennent pas le même rang.

**EXG-FON-109** — `wkf-pg` DOIT fournir une table `wkf_answer (traversal_id, interrupt_id, value jsonb, at)`, de clé primaire (`traversal_id`, `interrupt_id`).
**Justification** : une réponse d'interruption doit survivre à un redémarrage survenu entre la réponse et la reprise (EXG-FON-206).
**Critère d'acceptation** : réponse écrite, service coupé avant la reprise, reprise au redémarrage : le nœud lit la réponse.

**EXG-FON-110** — `wkf-pg` DOIT fournir une fonction SQL `wkf_purge(p_older_than interval, p_statuses wkf_traversal_status[])` qui supprime les traversées terminées dans les statuts donnés et plus anciennes que le délai, avec leurs filles, étapes, historiques et réponses.
**Justification** : [R2] constate que les points de reprise s'accumulent et renvoie au nettoyage périodique, sans fonction dédiée.
**Critère d'acceptation** : purge à 30 jours : les traversées terminées plus anciennes disparaissent avec leurs dépendances, celles en `suspended` restent.

**EXG-FON-111** — Le schéma `wkf-pg` DOIT être rejouable sur une base qui l'a déjà, et NE DOIT employer aucune construction absente des versions que vise [R1] §10.2.
**Justification** : règle de [R1] §10.2 ; un hôte applique le fichier entier à chaque déploiement.
**Critère d'acceptation** : application deux fois de suite sans erreur sur PostgreSQL 18.7 ; relecture du fichier contre la liste des constructions exclues de [R1] §10.2.

### 6.5 Paquet `wkf-flow`

#### 6.5.1 Exécution enveloppée

**EXG-FON-201** — `wkf-flow` DOIT définir la signature `CHECKPOINTER` (ouverture d'une traversée éventuellement fille ou rattachée à un fil, écriture d'un état, dernier état, historique, recherche d'une fille par sa position, lecture et écriture des réponses d'interruption) et en fournir une implémentation en mémoire. `wkf-pg` en fournit l'implémentation PostgreSQL.
**Justification** : `wkf-flow` reste sans dépendance de base ; les tests d'un hôte tournent sans PostgreSQL.
**Critère d'acceptation** : la même suite de tests de `wkf-flow` passe sur les deux implémentations.

**EXG-FON-202** — `wkf-flow` DOIT fournir `Runner.run` et `Runner.resume`, qui ouvrent la traversée par le `CHECKPOINTER`, branchent son point de reprise sur `Engine`, placent l'identifiant de traversée et l'environnement dans des clés Lwt et rendent l'identifiant avec l'issue.
**Justification** : c'est l'`invoke` de [R2] ; chaque hôte réécrit sinon ce câblage, comme l'hôte de référence l'a fait.
**Critère d'acceptation** : un handler lit l'identifiant de sa traversée par `Runner.current ()` et il égale celui que rend `Runner.run`.

#### 6.5.2 Sous-graphe

**EXG-FON-203** — `wkf-flow` DOIT fournir le foncteur `Subgraph`, paramétré par le passage parent vers fille (contexte et trace du parent vers contexte de la fille) et fille vers parent (trace de la fille vers sortie du nœud), écrits en OCaml. Le handler joue la fille identifiée par (traversée, nœud, rang de visite, branche 0). S'il trouve une fille terminée, il rend sa sortie sans la rejouer ; reprenable, il la reprend ; absente, il la lance.
**Justification** : le passage s'écrit en OCaml, jamais en gabarit stocké en base ([R1] §11) ; le nœud est refaisable par construction, ce qui en fait un `on_resume: rerun` sincère.
**Critère d'acceptation** : coupure du service pendant la fille ; à la reprise du parent, la fille reprend au nœud où elle était, aucun de ses nœuds terminés n'est rejoué.

**EXG-FON-204** — Une sortie de la fille qui porte `parent_next` DOIT devenir le `next` du nœud composite, soumis aux routes déclarées de ce nœud.
**Justification** : `Command.PARENT` de [R2] (passage de main entre agents), sans sortir du contrôle des routes.
**Critère d'acceptation** : une fille désigne un nœud du parent déclaré dans les routes, puis un nœud non déclaré : la première traversée y va, la seconde est interrompue avec le message de [R1] §2.2 bis.

#### 6.5.3 Éventail

**EXG-FON-205** — `wkf-flow` DOIT fournir le foncteur `Fanout`, paramétré par la liste des éléments (fonction du contexte et de la trace), l'entrée de chaque fille et la réunion des traces. Sa configuration porte `graph`, `max_branches` et `concurrency`. Plus d'éléments que `max_branches` est un échec du nœud qui nomme les deux nombres. Les filles s'exécutent au plus `concurrency` à la fois ; la réunion reçoit les traces dans l'ordre des éléments, quel que soit l'ordre de fin. Une fille interrompue fait échouer le nœud, en nommant chaque fille interrompue et son motif, sauf si la configuration porte `on_branch_failure: drop`, auquel cas la réunion reçoit les seules filles abouties et la liste des écartées.
**Justification** : `Send` de [R2], avec un ordre de réunion déterministe là où [R2] avertit que l'ordre des écritures d'une super-étape n'est pas garanti.
**Critère d'acceptation** : dix éléments, filles de durées aléatoires, `concurrency` 3 : jamais plus de 3 filles en vol (compteur instrumenté), réunion dans l'ordre des éléments sur 100 exécutions.

**EXG-FON-206** — `Subgraph` et `Fanout` DOIVENT être enregistrés comme `BOUNDED` : leur borne est celle du graphe fils, multipliée par `max_branches` pour l'éventail. Le chargement DOIT avertir quand le `max_cost` déclaré est inférieur à cette borne et retenir la borne calculée. Le catalogue de `wkf-flow`, qui charge un ensemble de graphes dans l'ordre de leurs références, DOIT refuser un cycle de références entre graphes en nommant les graphes ([R6] CC-R07).
**Justification** : la borne du parent reste vraie quand le travail est délégué ; une valeur déclarée à la main serait une seconde copie de la borne, qui diverge.
**Critère d'acceptation** : un éventail de `max_branches` 5 sur un fils de borne 12 donne 60 ; un graphe A qui joue B qui joue A est refusé avec « A → B → A ».

#### 6.5.4 Interruptions

**EXG-FON-207** — `wkf-flow` DOIT fournir `Interrupt.ask ~id ~schema payload` (sortie qui suspend avant le nœud suivant) et `Interrupt.await ~id ~schema payload` (sortie `await`). L'identifiant complet d'une interruption est `<traversée>:<nœud>:<visite>:<id>`.
**Justification** : les deux formes de §4 ; un identifiant déterministe permet de répondre à plusieurs interruptions à la fois, comme `Command(resume={id: valeur})` de [R2].
**Critère d'acceptation** : deux traversées identiques produisent les mêmes identifiants à identifiant de traversée près.

**EXG-FON-208** — `Runner.resume ~answers` DOIT valider chaque réponse par le lecteur atdgen enregistré sous le nom `schema` de l'interruption, refuser l'ensemble en nommant l'interruption et le champ fautif si une réponse est invalide, et sinon écrire les réponses par le `CHECKPOINTER` avant de reprendre.
**Justification** : `response_schema` de [R2] ; la personne qui répond apprend son erreur au moment de répondre, pas au nœud suivant.
**Critère d'acceptation** : réponse au champ manquant refusée sans reprise ni écriture ; réponse valide écrite puis lue par `Interrupt.answer`.

**EXG-FON-209** — Une fille d'éventail ou de sous-graphe qui s'interrompt DOIT faire rendre `await` au nœud composite, avec pour `pending` la liste des interruptions de ses filles et leurs identifiants complets.
**Justification** : plusieurs interruptions parallèles, comme dans [R2], sans perdre celles des autres branches.
**Critère d'acceptation** : éventail de trois branches dont deux s'interrompent : le parent est `suspended` avec deux interruptions ; une réponse aux deux fait aboutir la traversée, la branche déjà finie n'est pas rejouée.

#### 6.5.5 Vue d'état

**EXG-FON-210** — `wkf-flow` DOIT définir la signature `SCHEMA` (type de l'état, type de la mise à jour lu par atdgen, état vide, réducteur `apply`) et le foncteur `View`, qui replie le champ `update` des sorties dans l'ordre de la trace (`of_trail`) ou des traces d'un fil (`of_thread`). Une sortie sans `update` est ignorée ; une sortie dont `update` est refusée par le lecteur fait échouer la vue en nommant le nœud et le champ.
**Justification** : les reducers de [R2], sans état stocké à côté de la trace, qui serait une copie à tenir à jour.
**Critère d'acceptation** : un réducteur d'ajout et un réducteur de remplacement (`Overwrite`) testés sur une trace de cinq étapes ; une mise à jour malformée nomme son nœud.

#### 6.5.6 Flux

**EXG-FON-211** — `wkf-flow` DOIT fournir `Runner.stream`, qui rend un flux Lwt de parties `{ kind; ns; data }` pour les modes `Values` (vue d'état après chaque nœud, si un `SCHEMA` est fourni), `Updates`, `Custom` (émissions), `Checkpoints` et `Tasks` (début, fin, échec, retentative), et l'issue de la traversée. Les parties des traversées filles portent leur espace de noms.
**Justification** : `stream_mode` de [R2], sur les événements et les points de reprise existants.
**Critère d'acceptation** : un sous-graphe qui émet : les parties `Custom` de la fille portent `ns = ["noeud:<id>"]`, et le flux se ferme après la dernière partie.

#### 6.5.7 Mémoire longue

**EXG-FON-212** — `wkf-flow` DOIT définir la signature `STORE` (`put`, `get`, `delete`, `search` par préfixe d'espace de noms avec `limit`, `offset` et filtre d'égalité sur des champs, `list_namespaces`) et en fournir une implémentation en mémoire. `search` DOIT rendre ses résultats par `updated_at` décroissant puis clé croissante, dans toutes les implémentations.
**Justification** : `BaseStore` de [R2], dont l'ordre varie selon le stockage ; un ordre fixé évite qu'un test passe en mémoire et échoue en base.
**Critère d'acceptation** : la même suite sur les implémentations en mémoire et PostgreSQL.

**EXG-FON-213** — Une recherche avec `query` sur un stockage sans index vectoriel DOIT être refusée par un message qui nomme le stockage et l'absence d'index.
**Justification** : un résultat non classé rendu pour une recherche par similarité serait une réponse fausse qui a l'air juste.
**Critère d'acceptation** : test sur le message.

**EXG-FON-114** — `wkf-pg` DOIT fournir l'implémentation PostgreSQL de `STORE` sur une table `wkf_store (namespace text[], key text, value jsonb, created_at, updated_at)` de clé primaire (`namespace`, `key`), avec un index GIN sur `namespace`. La recherche par similarité PEUT s'appuyer sur pgvector, l'hôte fournissant la fonction de plongement.
**Justification** : schéma suggéré par [R2] (`stores`) ; pgvector reste optionnel pour ne pas l'imposer à qui ne s'en sert pas.
**Critère d'acceptation** : la suite d'EXG-FON-212 passe sur PostgreSQL 18.7, sans pgvector.

#### 6.5.8 Tests

**EXG-FON-214** — `wkf-flow` DOIT fournir un module `Testing` qui exécute le handler d'un nœud seul sur un contexte et une trace donnés, joue une traversée depuis un état construit par `State.patch`, et compare une trace à une liste attendue de nœuds et de champs de sortie.
**Justification** : `compiled.nodes["x"].invoke` et `update_state` suivi de `invoke(None)` de [R2] (`test`).
**Critère d'acceptation** : les tests de `wkf-llm` sont écrits avec ce module.

### 6.6 Paquet `wkf-llm`

**EXG-FON-301** — `wkf-llm` DOIT définir en ATD les messages `system`, `user`, `assistant` (avec `tool_calls { id; name; args }`) et `tool` (avec `tool_call_id`), et le réducteur `Messages` : remplacement en place sur identifiant connu, ajout en fin sur identifiant nouveau, `Remove id`, `Remove_all`. Un message sans identifiant en reçoit un, déterministe, de la forme `<traversée>:<nœud>:<visite>:<rang>`.
**Justification** : `add_messages` de [R2], dont l'attribution d'identifiant n'est pas documentée ; elle est fixée ici pour que deux reprises produisent les mêmes identifiants.
**Critère d'acceptation** : tests du réducteur sur les quatre opérations, et égalité des identifiants entre une traversée et sa reprise.

**EXG-FON-302** — Avant tout appel de modèle, `wkf-llm` DOIT vérifier que chaque message `assistant` porteur d'appels d'outil est suivi d'un message `tool` pour chacun de ses identifiants, et refuser sinon en nommant les identifiants sans réponse.
**Justification** : [R2] (`short-term-memory`, `handoffs`) avertit qu'un historique ainsi tronqué est refusé par le fournisseur ; le refus local nomme la cause.
**Critère d'acceptation** : un historique où manque une réponse d'outil est refusé avec l'identifiant manquant.

**EXG-FON-303** — `wkf-llm` DOIT définir la signature `TOOL` (nom, description, type des arguments en ATD, schéma JSON des arguments, exécution) et refuser un appel d'outil dont les arguments sont rejetés par le lecteur atdgen, en rendant au modèle un message `tool` qui nomme le champ fautif.
**Justification** : l'ATD donne à la fois le schéma présenté au modèle et la validation de ce qu'il rend.
**Critère d'acceptation** : arguments malformés : le message `tool` nomme le champ, et la boucle continue.

**EXG-FON-304** — `wkf-llm` DOIT définir la signature `MODEL` (requête : messages, outils, plafond de jetons, format de réponse structuré facultatif ; réponse : message, usage en jetons, raison d'arrêt) et NE DOIT dépendre d'aucun fournisseur.
**Justification** : [R1] §2.1 : le choix du fournisseur appartient à l'hôte.
**Critère d'acceptation** : `dune-project` de `wkf-llm` sans dépendance HTTP ; les tests emploient un modèle simulé.

**EXG-FON-305** — `wkf-llm` DOIT fournir les handlers `model_call` et `tool_node` (exécution des appels d'outil du dernier message, en parallèle borné par `concurrency`, réponses dans l'ordre des appels), et `Agent.graph`, qui produit la définition d'un graphe modèle, outils, modèle, avec l'arête de retour marquée `loop` et `max_visits` sur le nœud modèle égal au nombre maximal de tours.
**Justification** : `create_agent` et `ToolNode` de [R2] ; le graphe produit est une donnée, inspectable, dessinable et bornée (EXG-FON-021).
**Critère d'acceptation** : un agent à trois tours maximum sur un modèle simulé qui appelle toujours un outil : quatrième visite déviée vers la sortie, borne égale à 3 × (coût modèle + coût outils).

**EXG-FON-306** — `wkf-llm` DOIT définir la signature `MIDDLEWARE` (`before_model`, `after_model`, `wrap_model_call`, `wrap_tool_call`), composée dans l'ordre de [R2] : `before_*` du premier au dernier, `after_*` du dernier au premier, `wrap_*` imbriqués, le premier englobant les autres. Un intercepteur qui rend `jump_to` le fait par le champ `next`, sous le contrôle des routes déclarées.
**Justification** : les intercepteurs de [R2], sans second mécanisme de routage.
**Critère d'acceptation** : trois intercepteurs journalisants ; l'ordre des appels relevé égale celui de [R2].

**EXG-FON-307** — `model_call` DEVRAIT émettre les fragments de réponse par `Wkf.Run.emit`, sous la forme `{ "kind": "token", "text": … }`, quand le `MODEL` de l'hôte sert en flux, et `Stream` DOIT les présenter en mode `Messages`.
**Justification** : le mode `messages` de [R2].
**Critère d'acceptation** : modèle simulé en flux de 50 fragments : 50 parties `Messages` dans l'ordre, puis la sortie complète du nœud.

### 6.7 Cache

**EXG-FON-401** — Un paquet PEUT fournir `Cache.wrap ~key ~ttl_s (module H)`, qui rend un handler mémoïsé sur la clé calculée à partir de la configuration, du contexte et de la trace, et marque sa sortie `"cached": true` sur un succès servi du cache. Un handler dont la sortie porte `price`, `suspend` ou `await` NE DOIT PAS être mis en cache.
**Justification** : `CachePolicy` de [R2] ; un prix ou une interruption servis du cache changeraient la facturation ou le déroulé d'une autre traversée.
**Critère d'acceptation** : second appel dans le délai servi du cache ; sortie avec `price` jamais mise en cache.

### 6.8 Exigences non fonctionnelles

**EXG-PERF-001** — Le calcul de borne (EXG-FON-020 et 021) DOIT prendre moins de 10 ms pour un graphe de 200 nœuds, 400 arêtes et un plafond de 50, sur l'environnement de recette.
**Justification** : il s'exécute au chargement de chaque graphe, au démarrage du service.
**Critère d'acceptation** : banc dans `test/`, médiane de 100 exécutions consignée dans le journal des travaux.

**EXG-PERF-002** — L'historique (EXG-FON-102) DOIT ajouter exactement une ligne par point de reprise, quelle que soit la longueur de la trace.
**Justification** : un historique qui recopierait la trace croîtrait comme le carré du nombre de nœuds.
**Critère d'acceptation** : comptage des lignes et de leur taille sur des traversées de 2, 10 et 40 nœuds.

**EXG-PERF-003** — Une traversée qui n'emploie aucun ajout de ce document NE DOIT PAS écrire plus de points de reprise qu'au commit `c64eb51`.
**Justification** : les ajouts ne se paient que s'ils servent.
**Critère d'acceptation** : comptage des appels au point de reprise sur le graphe d'exemple, avant et après.

**EXG-EXP-001** — Tout refus et toute interruption introduits par ce document DOIVENT nommer l'objet en cause (nœud, graphe, champ, identifiant d'interruption) dans leur message.
**Justification** : règle de [R1] (« un refus qui dirait seulement… n'aiderait personne »).
**Critère d'acceptation** : relecture des messages dans les tests ; aucun message sans nom d'objet.

**EXG-EXP-002** — Chaque paquet DOIT déclarer toutes ses dépendances dans son `(libraries …)` et dans le `depends` du `dune-project`, et s'installer dans un switch opam vierge.
**Justification** : ce qui manque au `depends` ne se voit pas sur la machine de l'auteur ([R1] §12.1).
**Critère d'acceptation** : `opam install` de chaque paquet dans un conteneur vierge.

**EXG-EXP-003** — Chacun des deux dépôts DOIT avoir son `check_separation.sh`, qui couvre les répertoires de ses paquets (`lib` pour `wkf` ; `wkf-flow`, `wkf-pg` et `wkf-llm` pour les extensions).
**Justification** : la règle de séparation vaut pour tout le code, et un dépôt ne lit pas l'arbre de l'autre.
**Critère d'acceptation** : chaque script échoue quand un mot du domaine est ajouté à un commentaire d'un de ses paquets (`wkf-flow` pour le second).

**EXG-EXP-004** — Chaque lot (§10) DOIT arriver avec ses tests, et chaque suite DOIT être validée en cassant volontairement le code qu'elle couvre, le constat consigné dans le journal des travaux.
**Justification** : une suite qui passe sur du code cassé est pire que pas de tests.
**Critère d'acceptation** : une ligne `RESULT` par suite dans `travaux.log`, qui nomme la mutation et l'assertion qui l'a vue.

**EXG-EXP-005** — Les tests de `wkf-pg` DOIVENT créer leur base, la supprimer en sortie (`trap EXIT INT TERM`), et échouer avec un message qui nomme la variable de connexion quand PostgreSQL est inaccessible, sans se déclarer réussis.
**Justification** : une suite sautée en silence passe pour une suite verte.
**Critère d'acceptation** : lancement sans serveur : échec, message explicite, code de sortie non nul.

**EXG-EXP-006** — Toute rupture de type public ou de schéma DOIT être listée dans `CHANGES.md`, avec le geste de migration pour l'hôte.
**Justification** : §11.
**Critère d'acceptation** : relecture de `CHANGES.md` à la fin de chaque lot.

## 7. Choix de conception

**CC-01 — Quatre paquets opam dans deux dépôts.**
Options : un paquet unique ; un dépôt par paquet ; un dépôt à plusieurs paquets ; deux dépôts. Retenu : quatre paquets (`wkf`, `wkf-pg`, `wkf-flow`, `wkf-llm`), `wkf` dans son dépôt, projet indépendant et minimal, et les trois autres ensemble dans un second dépôt, qui épingle le premier. Le paquet unique imposerait caqti à qui n'a pas de base et un module de messages de modèle à qui n'en appelle pas. Un dépôt par paquet séparerait `wkf-pg` et `wkf-llm` de `wkf-flow`, dont ils dépendent et avec lequel ils évoluent. Un dépôt unique ferait du moteur de graphes un cadriciel de graphes à état et de messages de modèle, ce que son contrôle de séparation exclut. Le contrat entre le cœur et les extensions est une liste finie, publiée en numéro de version avec bornes ; la distribution (épinglage, numérotation, ordre de publication, conditions de réexamen de ce choix) est détaillée en [R6] §7.6, CC-R11 et CC-R12.

**CC-02 — Le parallélisme dans un nœud, pas dans la marche.**
Options : super-étapes parallèles à la manière de Pregel ([R2], `pregel`) ; éventail logé dans un nœud composite. Retenu : l'éventail. Les super-étapes exigent des canaux, des réducteurs appliqués à l'écriture, une super-étape transactionnelle et des écritures en attente pour les nœuds réussis d'une étape en échec ; elles rompent la règle d'un seul nœud en vol sur laquelle reposent les deux points de reprise de [R1] §8.2. L'éventail garde la marche séquentielle : chaque fille est une traversée ordinaire, avec ses propres points de reprise. Ce que l'on perd : la jonction de branches parallèles de longueurs différentes en un nœud quelconque (`defer` de [R2]), qui s'exprime en éventail sur des sous-graphes.

**CC-03 — Cycles déclarés, bornés par le plafond.**
Options : graphe acyclique strict et boucle par un foncteur qui rejoue un sous-graphe ; cycles libres ; cycles marqués. Retenu : cycles marqués (EXG-FON-018), avec la borne par parcours de longueur bornée (EXG-FON-020) et par composantes (EXG-FON-021). L'acyclicité de [R1] §1 n'était pas nécessaire au calcul de la borne : le plafond de nœuds suffit à la rendre finie, et le prix étant fixé une fois par le nœud d'entrée, il suffit qu'il la couvre. Les cycles libres sont rejetés parce qu'ils suppriment le filet contre le cycle écrit par erreur ; le foncteur de boucle, parce qu'il cache dans un nœud ce que le graphe peut dire et dessiner.

**CC-04 — Deux formes d'interruption.**
Options : `interrupt()` au milieu d'un nœud rejoué depuis son début, avec appariement positionnel ([R2]) ; suspension entre deux nœuds seule ; suspension et attente. Retenu : les deux formes. La suspension entre deux nœuds (un nœud demande, le suivant lit la réponse) est la forme recommandée : aucun code n'est rejoué, ce qui écarte les pièges que [R2] énumère (effets de bord avant l'interruption, `try` trop large, boucle sur `interrupt()`). L'attente (`await`) existe parce qu'un nœud composite n'a pas fini quand sa fille attend ; elle est réservée aux nœuds `rerun` (EXG-FON-007). L'appariement positionnel est rejeté : chaque interruption porte un identifiant.

**CC-05 — La réponse d'interruption hors du contexte.**
Options : réponse placée dans le contexte au moment de la reprise ; réponse écrite par le `CHECKPOINTER` et lue par `Interrupt.answer`. Retenu : la seconde. Le contexte appartient à l'hôte et le moteur ne le lit pas ([R1] §3.2) ; y insérer une clé imposerait une convention à tous les handlers. La réponse écrite survit à un redémarrage entre la réponse et la reprise (EXG-FON-109).

**CC-06 — L'état, vue repliée sur la trace.**
Options : canaux d'état stockés à côté de la trace ; vue calculée. Retenu : la vue. Un état stocké est une seconde représentation de ce que la trace dit déjà, qu'une correction de l'un laisserait diverger de l'autre. Le coût du repli est linéaire en longueur de trace, bornée par le plafond.

**CC-07 — Durabilité synchrone seule.**
Options : modes `exit`, `async` et `sync` de [R2] ; mode synchrone seul. Retenu : synchrone. [R1] §8.4 pose qu'un point de reprise non écrit interrompt la traversée ; les modes `exit` et `async` acceptent de perdre des points pour gagner du temps, ce qu'aucune mesure ne justifie ici : deux écritures par nœud pèsent peu devant un appel de service extérieur.

**CC-08 — Retentative et délai dans le cœur.**
Options : enveloppe de handler ; politique du nœud. Retenu : politique du nœud. Une enveloppe cache les tentatives au moteur : pas d'événement, pas de compte dans la borne (EXG-FON-017), pas de lien avec `on_resume` (EXG-FON-012).

**CC-09 — Émission et informations d'exécution par clé Lwt.**
Options : paramètres supplémentaires de `HANDLER.run` ; clés Lwt posées par le moteur autour de l'exécution. Retenu : clés Lwt. Changer la signature de `run` casse tous les handlers ; la clé Lwt suit la chaîne de promesses et sépare deux traversées concurrentes, procédé que l'hôte de référence emploie déjà pour sa connexion.

**CC-10 — Empreinte du graphe plutôt qu'épinglage de version.**
Options : épingler chaque traversée à la version de graphe qui l'a ouverte, en gardant toutes les versions chargées ; appliquer le dernier graphe sans contrôle, comme [R2] ; appliquer le dernier graphe et refuser par défaut une reprise dont l'empreinte diffère. Retenu : le troisième. L'épinglage oblige à garder en mémoire autant de versions qu'il reste de traversées reprenables ; l'absence de contrôle laisse une configuration changée s'appliquer sans que rien le dise.

**CC-11 — Historique par position dans la trace.**
Options : état complet par ligne d'historique ; ligne de métadonnées avec la longueur de trace. Retenu : la longueur de trace (EXG-FON-102), puisque les étapes sont déjà en ajout seul dans `wkf_traversal_step` ; c'est l'idée du `DeltaChannel` de [R2], appliquée à la trace.

## 8. Hypothèses et dépendances

- **H-01** : OCaml 4.14 ou ultérieur, Lwt 5, atdgen 2, ocamlgraph 2, comme `wkf` aujourd'hui ; `Lwt_unix` (paquet `lwt`, bibliothèque `lwt.unix`) devient une dépendance du cœur par EXG-FON-016.
- **H-02** : caqti 2.2 ou ultérieur pour `wkf-pg` ; le comportement de [R3] est supposé stable.
- **H-03** : `Digest` de la bibliothèque standard (MD5) suffit à l'empreinte d'EXG-FON-008, qui détecte un changement et ne protège contre aucune falsification.
- **H-04** : le schéma JSON des arguments d'outil (EXG-FON-303) s'obtient depuis l'ATD par `atdcat` ; la disponibilité de cette sortie dans atd 2.16 n'a pas été vérifiée (point ouvert PO-04).
- **H-05** : l'annulation par `Lwt.cancel` (EXG-FON-014) n'interrompt que les promesses annulables ; un appel bloquant hors Lwt n'est pas interrompu.

## 9. Risques

| Id | Description | Probabilité | Impact | Réduction |
|---|---|---|---|---|
| RQ-01 | Un hôte emploie `Fanout` avec une connexion partagée par clé Lwt, et deux branches requêtent en même temps | forte sans consigne | interruption avec l'erreur de [R3] | EXG-FON-104 ; le README de `wkf-flow` documente l'obligation d'une connexion par branche |
| RQ-02 | La borne par parcours bornés est grossière pour un graphe à nœuds ouverts et plafond élevé, et l'hôte affiche un prix trop haut | moyenne | prix annoncé excessif | drapeau `coarse` (EXG-FON-022) ; déclarer les routes ou `max_visits` resserre la borne |
| RQ-03 | Un handler annulé par délai a déjà envoyé sa requête | moyenne | coût payé deux fois après retentative | la retentative exige `rerun` (EXG-FON-012), donc un travail déclaré refaisable |
| RQ-04 | Les ruptures de types publics (§11) cassent la compilation de l'hôte en profil de développement | certaine | correction de code chez l'hôte | `CHANGES.md` (EXG-EXP-006) ; ruptures groupées dans les lots F0 et F2 |
| RQ-05 | Les filles d'éventail multiplient les lignes de traversée | moyenne | volume de la base | purge (EXG-FON-110) |
| RQ-06 | Le périmètre de `wkf-llm` suit une API de [R2] qui change vite (plusieurs fonctions exigent LangGraph 1.2 ou ultérieur) | forte | spécification datée | `wkf-llm` en dernier lot ; [R2] daté au §3 |

## 10. Lots

| Lot | Paquet | Contenu | Exigences |
|---|---|---|---|
| F0 | `wkf` | sortie dans `Node_finished`, émission, informations d'exécution, drain, `await`, empreinte, `rewind`, `patch` | 001 à 010 |
| F1 | `wkf` | retentative, délai, défauts du graphe, horloge injectée, coût multiplié | 011 à 017 |
| F2 | `wkf` | cycles déclarés, `max_visits`, bornes, verdicts, dessin | 018 à 024, PERF-001 |
| F3 | `wkf-pg` | chargement, historique, colonnes de filiation, reprise au démarrage, rejeu, fils, réponses, purge | 101 à 111, PERF-002 |
| F4 | `wkf-flow` | `CHECKPOINTER`, `Runner`, `Subgraph`, `Fanout`, interruptions, `View`, `Stream`, `Testing` | 201 à 211, 214 |
| F5 | `wkf-flow`, `wkf-pg` | `STORE` en mémoire et en PostgreSQL | 212, 213, 114 |
| F6 | `wkf-llm` | messages, outils, modèle, agent, intercepteurs, flux de jetons | 301 à 307 |
| F7 | à décider | cache | 401 |

L'ordre suit les dépendances. F0 et F3 suffisent à un hôte pour reprendre ses traversées après un redémarrage et rejouer un nœud sur une trace figée ; F1 lui permet de retirer la retentative de ses handlers ; F4 lui donne les sous-graphes. Les exigences EXG-PERF-003 et EXG-EXP-001 à 006 s'appliquent à tous les lots.

## 11. Compatibilité avec un hôte au commit `c64eb51`

Ruptures de types publics :

- `Event.Node_finished` reçoit le champ `output` : un filtrage par motif qui énumère les champs sans `; _` ne compile plus quand l'avertissement 9 est une erreur, ce qui est le cas du profil de développement de dune ;
- `Engine.outcome` reçoit le constructeur `Drained`, et `Suspended` le champ `pending` : un filtrage exhaustif doit traiter le nouveau cas ;
- `Cost.verdict` perd `Unbounded`, et `Within` et `Over` reçoivent `coarse` ;
- `Loaded.error` reçoit `Retry_without_rerun`, `Invalid_policy`, `Invalid_max_visits` et `Unknown_graph_reference` ; `Loaded.warning` reçoit `Loop_without_limit`.

La liste complète, avec le geste de migration de chaque rupture, est au §7.1 de [R6].

Sans rupture :

- les nouveaux champs de `definition.atd` et `state.atd` sont optionnels ou ont un défaut ; un graphe et un état écrits au commit `c64eb51` se relisent ;
- les colonnes ajoutées au schéma sont nullables et les tables sont nouvelles ; `wkf_save_state` garde sa signature.

## 12. Amendements à [R1]

À appliquer avec le lot qui les rend vrais :

- §1 : l'acyclicité devient l'absence de cycle non déclaré ; la borne repose sur le plafond de nœuds (F2) ;
- §1, tableau « on n'a pas » : la ligne « des régions parallèles » est précisée : pas de super-étapes parallèles, un éventail dans un nœud (F4) ;
- §2.3 : la liste des champs réservés devient `next`, `price`, `failure`, `suspend`, `await`, `retryable`, `pending` (F0, F1) ;
- §5 : la politique d'échec reçoit la retentative, préalable à `on_failure` (F1) ;
- §6.2 : le chemin le plus cher devient la borne par parcours bornés et par composantes (F2) ;
- §8.6 : l'historique en ajout seul et les colonnes de filiation (F3) ;
- §10.3 : `ocamlgraph` sert toujours à nommer les cycles non déclarés et à condenser les composantes (F2) ;
- §11 : la ligne « Un statechart » demeure ; s'y ajoutent l'exécution à super-étapes (CC-02), l'appariement positionnel des interruptions (CC-04) et les modes de durabilité non synchrones (CC-07) ;
- §13 : points 1, 2, 4, 11 et 16 bis.

## 13. Points ouverts

| Id | Question | Responsable de la décision |
|---|---|---|
| PO-01 | Noms des paquets : `wkf-flow`, `wkf-pg`, `wkf-llm` sont provisoires | P.-A. Voye |
| PO-02 | `Stream` : flux non borné, ou borné avec compteur de parties perdues quand le consommateur est lent. **Tranché le 15 décembre 2026 : borné, avec compteur** (`Stream.lost`, partie `{"lost": n}`) | P.-A. Voye |
| PO-03 | L'hôte de référence adopte-t-il les cycles (F2), ou seulement F0, F1 et F3 | P.-A. Voye |
| PO-04 | Production du schéma JSON des arguments d'outil depuis l'ATD (`atdcat`, H-04), ou écriture à la main vérifiée par test. **Défaut codé** : `atdcat -jsonschema` (atd 2.16), par une règle dune ; à confirmer | P.-A. Voye |
| PO-05 | Version de pgvector supportée, si F5 retient la recherche par similarité. **Défaut codé** : F5 livré sans recherche par similarité ; `Store_pg` refuse une requête `query` en nommant l'index absent ; à confirmer | P.-A. Voye |
| PO-06 | Le cache (F7) : paquet à part, module de `wkf-flow`, ou abandon faute d'usage | P.-A. Voye |
| PO-07 | Version minimale de PostgreSQL : [R1] §10.2 exclut les constructions de la version 15, sans fixer de plancher. **Tranché le 15 décembre 2026 : PostgreSQL 17**, vérifié à l'application de `wkf_pg.sql` | P.-A. Voye |

## 14. Historique des révisions

| Version | Date | Auteur | Nature |
|---|---|---|---|
| 0.1 | 2026-12-14 | P.-A. Voye (rédaction assistée) | rédaction initiale, d'après [R2] et l'existant au commit `c64eb51` |
| 0.2 | 2026-12-15 | P.-A. Voye (rédaction assistée) | amendements issus de la conception détaillée ([R6] §13) : chiffres de l'hôte de référence, visite refusée comptée, colonne `attempt` retirée, cycle de références confié au catalogue de `wkf-flow` |
| 0.3 | 2026-12-16 | P.-A. Voye (rédaction assistée) | deux dépôts : CC-01 réécrit, EXG-EXP-003 par dépôt ; renvoi à [R6] 0.3 |
| 0.4 | 2026-12-16 | P.-A. Voye (rédaction assistée) | statut : F0 à F6 livrés ; EXG-FON-005 bis (`await` sous drain, cœur 0.2.1) ; PO-02 et PO-07 tranchés, défauts codés de PO-04 et PO-05 |
