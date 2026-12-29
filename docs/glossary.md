# Glossary

Shared terms used across the docs. Other documents link here instead of redefining a term.
Storage mechanics (projector `Projector`, checkpoint `ProjectionCheckpoint`, outbox) are described where they are used, in [data management](data_management.md) and [data architecture](data_architecture.md).
Terms marked *(planned)* have no implementation yet. A name in parentheses is the type that implements the term, in `LexcalliCore` unless noted.

## Content

- **Learning content:** words, collocations, expressions, meanings, and example sentences, with supporting images and audio.
- **Note** (`Note`): one item of learning content: a word, a collocation, or a phrase such as *πώς σε λένε;*. Its fields hold the term, its meaning, and supporting data. The app shows notes as *words*.
- **Note type** *(planned)*: defines a note's fields and the cards generated from it. Today every note has the same fixed fields.
- **Card** (`Card`): a study prompt generated from a note in one direction (`CardDirection`): forward (term → meaning) or reverse (meaning → term).
- **Deck** (`Deck`; `DeckSummary` in lists): a group of notes; each note belongs to exactly one deck. It is the unit of import and export, and the pool that exercises draw distractors from.
- **Topic:** a group of related notes for practice, possibly spanning decks, for example *greetings* or a confusable pair. Likely stored as tags; not built yet.
- **Collection:** all of a learner's data. In the app, a `Library` gives views access to it through the store protocols (`DeckStore`, `ReviewStore`) and the media library (`MediaLibrary`).
- **Media** (`MediaReference`): images and audio referenced by notes, stored by content hash in the media library (`MediaLibrary`).

## Practice

- **Practice mode** (`PracticeMode`): Flashcards (the default) or Mixed (a choice among eligible Flashcards, writing and Pick-one exercises). Mixed is unlocked per deck by a saved card review, not by scheduling state.
- **Practice session** (`PracticeSession`): one period of practice, stored with its mode and status (`PracticeSession.Status`), *open* or *ended*. It groups the card and exercise review events recorded during it.
- **Study queue** (`StudyQueue`): the cards a practice session will show, built once when it opens, one card per note.
- **Practice run** (`PracticeRun`): a session's queue paired with the exercise frozen for each card; each entry is a practice item (`PracticeItem`). It takes answers only while its session is open.
- **Exercise type** (`ExerciseKind`): a kind of interaction: flashcard, Pick-one, writing, Match pairs. Its interaction and validation rules (for example, the option count and same-deck distractors for Pick-one) belong to the type, implemented as an exercise strategy (`ExerciseStrategy`: `FlashcardExercise`, `PickOneExercise`, `WritingExercise`, `MatchPairsExercise`). The exercise engine (`ExerciseEngine`) picks among the strategies of a practice mode.
- **Exercise** (`ExercisePrompt`): an exercise type applied to one or more cards when shown, for example a Pick-one exercise on a reverse card. Its prompt and expected answer are frozen for the current practice item; confirming it stores an immutable attempt.
- **Exercise attempt** (`ExerciseAttempt`): the learner's confirmed response to an exercise, retained with what was shown. Writing stores the raw text; Pick-one stores the selected option; Match pairs stores the pairing.
- **Reference role:** how an exercise uses a card it shows. The *target* is the card the exercise assesses; a *distractor* is a wrong option (Pick-one); a *companion* is another full item the learner works with but that isn't assessed (Match pairs).
- **Scheduled review:** a card review that contributes to future scheduling. Not every exercise attempt is a scheduled review.

## Scheduling and history

- **Card review event** (`CardReviewEvent`): the record of one scheduled review, in the card review log.
- **Exercise review event** (`ExerciseEvent`): the immutable record of one exercise attempt, in the exercise review log.
- **Card review log** and **exercise review log**: the two separate append-only logs, both written through the review store (`ReviewStore`); see [data layering](data_layering.md#review-logs).
- **Rating** (`Rating`): the FSRS rating for a card, 1–4 (Again, Hard, Good, Easy).
- **Exercise grade** *(planned)* (`ExerciseGrade`): the optional grade frozen in an exercise event when it is recorded: Again, Hard, or Good, never Easy. Only the target card is rated. Match pairs and pre-v3 events have no grade; replay never re-grades them.
- **Scheduling observation** *(planned)*: the projector's input from a card event or a graded exercise event: card, rating, and review position. It does not copy an event into the other log.
- **Review position** (`ReviewPosition`): answer time in whole milliseconds followed by the event's UUID idempotency key; the deterministic ordering key across both logs.
- **Card state** (`CardState`): new, learning, review, or relearning (0–3).
- **Scheduling state** (`CardScheduling`): a card's FSRS memory state and due date. It must stay consistent with the card's scheduling observations; the combined input from both logs is the target design.
- **Baseline** (`SchedulingBaseline`): a card's starting scheduling state, where projection and recalculation begin: a new card's state, or (planned) the state imported from Anki together with the imported events it already reflects.

## Identity and lifecycle

- **Idempotency key** (`idempotencyKey` on each event): a client-generated UUID on every review event, so a retried write is recorded once.
- **Tombstone** *(planned)*: a marker left by deleted content, so export and sync can propagate the deletion.

## Anki mapping

Lexcalli keeps its own names and schema; Anki names appear only at the import/export boundary.

| Lexcalli | Anki | Notes |
| --- | --- | --- |
| Note | note (`guid`) | |
| Note type | notetype | the learner maps its fields (term, meaning, optional fields) and card directions on first import; remembered per note type |
| Card | card (note + template `ord`) | forward and reverse match *Basic (and reversed card)* |
| Deck | deck | |
| Topic | tag | if topics are stored as tags (open) |
| Collection | collection (`.colpkg`) | |
| Media | media file | stored by content hash, referenced by filename |
| Card review event | `revlog` entry | |
| Rating | `ease` | same numbering |
| Card state | card `type` | same numbering |
| Scheduling state | card FSRS data and due date | |
| Baseline | card state at import | |
| Tombstone | `grave` | |
| Idempotency key | — | derived from the `revlog` id on import |
| Exercise review event | — | Lexcalli only; what happens on export is open |
| Practice session | — | not exported |
