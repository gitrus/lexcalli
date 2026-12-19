import GRDB

func createPracticeMixes(_ database: Database) throws {
    // Both answer logs still reference practice_session. GRDB validates them after the replacement is in place.
    try database.execute(
        sql: """
            CREATE TABLE practice_mix (
                id BLOB NOT NULL PRIMARY KEY,
                name TEXT NOT NULL,
                next_deck_id BLOB REFERENCES deck(id)
            );
            CREATE TABLE practice_mix_deck (
                mix_id BLOB NOT NULL REFERENCES practice_mix(id) ON DELETE CASCADE,
                deck_id BLOB NOT NULL REFERENCES deck(id),
                position INTEGER NOT NULL,
                PRIMARY KEY (mix_id, deck_id),
                UNIQUE (mix_id, position)
            );
            CREATE TABLE practice_session_v4 (
                id BLOB NOT NULL PRIMARY KEY,
                mix_id BLOB REFERENCES practice_mix(id),
                first_deferred_position INTEGER,
                opened_at INTEGER NOT NULL,
                ended_at INTEGER,
                mode INTEGER NOT NULL DEFAULT 0 CHECK (mode IN (0, 1))
            );
            DROP INDEX practice_session_deck;
            CREATE TABLE practice_session_deck (
                session_id BLOB NOT NULL REFERENCES practice_session(id),
                deck_id BLOB NOT NULL REFERENCES deck(id),
                position INTEGER NOT NULL,
                eligible_count INTEGER,
                planned_count INTEGER,
                exercises_unlocked INTEGER NOT NULL CHECK (exercises_unlocked IN (0, 1)),
                PRIMARY KEY (session_id, deck_id),
                UNIQUE (session_id, position)
            );
            INSERT INTO practice_session_v4 (id, opened_at, ended_at, mode)
                SELECT id, opened_at, ended_at, mode FROM practice_session;
            INSERT INTO practice_session_deck (session_id, deck_id, position, exercises_unlocked)
                SELECT id, deck_id, 0, mode FROM practice_session;
            DROP TABLE practice_session;
            ALTER TABLE practice_session_v4 RENAME TO practice_session;
            CREATE INDEX practice_session_open ON practice_session(ended_at);
            CREATE INDEX practice_session_deck_lookup ON practice_session_deck(deck_id, session_id);
            CREATE TABLE practice_session_item (
                session_id BLOB NOT NULL,
                deck_id BLOB NOT NULL,
                position INTEGER NOT NULL,
                note_id BLOB NOT NULL,
                direction INTEGER NOT NULL,
                PRIMARY KEY (session_id, note_id),
                UNIQUE (session_id, position),
                FOREIGN KEY (session_id, deck_id) REFERENCES practice_session_deck(session_id, deck_id),
                FOREIGN KEY (note_id, direction) REFERENCES card(note_id, direction)
            );
            """)
}
