import Foundation
import Testing

@testable import LexcalliCore

struct ProjectorTests {
    let start = Date(timeIntervalSince1970: 1_800_000_000)
    let cardID = Card.ID(noteID: UUID(), direction: .forward)
    let projector = Projector()

    /// Reviews over a few weeks, with two on the same day and a lapse.
    var history: [SchedulingObservation] {
        let ratings: [(days: Double, rating: Rating)] = [
            (0, .good), (0.01, .again), (1, .good), (3, .hard), (3.2, .good), (10, .easy), (30, .again), (31, .good),
        ]
        return ratings.map { review in
            SchedulingObservation(
                CardReviewEvent(
                    sessionID: UUID(), cardID: cardID, rating: review.rating,
                    answeredAt: start.addingTimeInterval(review.days * 86_400 + 0.000_4)))
        }
    }

    var new: CardProjection { CardProjection(cardID: cardID, baseline: .new(due: start)) }

    @Test func newCardHasNoCheckpoint() {
        #expect(new.checkpoint == nil)
        #expect(new.scheduling == .new(due: start))
    }

    @Test func incrementalApplicationEqualsRebuild() throws {
        // Given a full rebuild of the history
        let events = history
        let rebuilt = try projector.rebuild(cardID: cardID, baseline: .new(due: start), observations: events)

        // When / Then
        for split in 0...events.count {
            let first = try projector.project(new, observations: Array(events.prefix(split)))
            let second = try projector.project(first, observations: events.shuffled())
            #expect(second == rebuilt, "split at \(split)")
        }

        // Then
        #expect(rebuilt.scheduling.reps == events.count)
        #expect(rebuilt.scheduling.lapses >= 1)
        #expect(
            rebuilt.checkpoint
                == ProjectionCheckpoint(position: events[events.count - 1].position, eventCount: events.count))
    }

    @Test func eventIsNeverAppliedTwice() throws {
        // Given a projected history
        let events = history
        let once = try projector.project(new, observations: events)

        // When
        let again = try projector.project(once, observations: events)

        // Then
        #expect(again == once)
    }

    @Test func detectsEventEarlierThanCheckpoint() throws {
        // Given a projection missing the first answer
        let events = history
        let projected = try projector.project(new, observations: Array(events[1...]))

        // When an earlier answer is delivered late, as import or sync could, then it is reported
        #expect(throws: ProjectionError.outOfOrder(cardID)) {
            try projector.project(projected, observations: events)
        }

        // When
        let recalculated = try projector.rebuild(cardID: cardID, baseline: projected.baseline, observations: events)
        let rebuilt = try projector.rebuild(cardID: cardID, baseline: .new(due: start), observations: events)

        // Then
        #expect(recalculated == rebuilt)
    }

    @Test func detectsMissingEventBeforeCheckpoint() throws {
        // Given a projected history
        let events = history
        let projected = try projector.project(new, observations: events)

        // When / Then
        #expect(throws: ProjectionError.outOfOrder(cardID)) {
            try projector.project(projected, observations: Array(events.dropFirst()))
        }
    }

    @Test func rejectsEventOfAnotherCard() throws {
        // Given a review of the note's other direction
        let other = CardReviewEvent(
            sessionID: nil, cardID: Card.ID(noteID: cardID.noteID, direction: .reverse), rating: .good,
            answeredAt: start)

        // When / Then
        #expect(throws: ProjectionError.foreignEvent(other.idempotencyKey, expected: cardID)) {
            try projector.project(new, observations: [SchedulingObservation(other)])
        }
    }

    @Test func baselineCoversImportedEvents() throws {
        // Given a baseline that already covers imported reviews
        let events = history
        let imported = Array(events.prefix(5))
        let importedState = try projector.project(new, observations: imported).scheduling
        let baseline = SchedulingBaseline(
            scheduling: importedState,
            checkpoint: ProjectionCheckpoint(
                position: imported[imported.count - 1].position, eventCount: imported.count)
        )
        let start = CardProjection(cardID: cardID, baseline: baseline)

        // When
        let incremental = try projector.project(start, observations: events)
        let rebuilt = try projector.rebuild(cardID: cardID, baseline: baseline, observations: events)

        // Then only the later reviews are applied
        #expect(incremental == rebuilt)
        #expect(incremental.scheduling.reps == events.count)
        #expect(try projector.project(start, observations: imported) == start)
    }

    @Test func orderTiesBreakByIdempotencyKey() throws {
        // Given two answers in the same millisecond
        let time = start.addingTimeInterval(60)
        let a = CardReviewEvent(sessionID: nil, cardID: cardID, rating: .again, answeredAt: time)
        let b = CardReviewEvent(sessionID: nil, cardID: cardID, rating: .easy, answeredAt: time)
        let observations = [a, b].map(SchedulingObservation.init)

        // When
        let arrived = try projector.project(new, observations: observations)
        let reversed = try projector.project(new, observations: observations.reversed())

        // Then
        #expect(arrived == reversed)
    }

    @Test func eventTimesKeepWholeMilliseconds() {
        let event = CardReviewEvent(
            sessionID: nil, cardID: cardID, rating: .good, answeredAt: Date(timeIntervalSince1970: 1.234_56))

        #expect(event.answeredAt == Date(milliseconds: 1_235))
        #expect(event.answeredAt.milliseconds == 1_235)
    }

    @Test func goodMovesNewCardIntoTheFuture() throws {
        // Given a Good review
        let event = CardReviewEvent(sessionID: nil, cardID: cardID, rating: .good, answeredAt: start)

        // When
        let projected = try projector.project(new, observations: [SchedulingObservation(event)])

        // Then
        #expect(projected.scheduling.state != .new)
        #expect(projected.scheduling.due > start)
        #expect(projected.scheduling.lastReview == start)
    }
}
