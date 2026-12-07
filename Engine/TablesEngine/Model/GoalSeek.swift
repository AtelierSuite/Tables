import Foundation

/// What Goal Seek came to.
public struct GoalSeekResult: Hashable, Sendable {
    /// Whether the formula reached the value asked for.
    public var isFound: Bool
    /// The input that came closest.
    public var input: Double
    /// What the formula comes to with that input.
    public var value: Double
}

public enum GoalSeekFailure: Error, Hashable, Sendable {
    /// The cell to set has no formula, or does not come to a number.
    case notAFormula
    /// The cell to change holds a formula, or something that is not a number.
    case notAnInput
    /// Nothing tried moved the formula's result.
    case noEffect
}

extension Workbook {
    /// Changes the number in `input` until the formula in `formula` comes to
    /// `target`, as Excel's Goal Seek does. The workbook is left with the
    /// input that came closest, found or not.
    @discardableResult
    public mutating func goalSeek(
        formula: CellAddress, target: Double, changing input: CellAddress, onSheetAt index: Int
    ) throws(GoalSeekFailure) -> GoalSeekResult {
        guard sheets.indices.contains(index), sheets[index][formula].formula != nil,
              case .number = sheets[index][formula].value else { throw .notAFormula }
        let start: Double
        switch sheets[index][input].value {
        case .number(let number) where sheets[index][input].formula == nil: start = number
        case .empty where sheets[index][input].formula == nil: start = 0
        default: throw .notAnInput
        }

        var trial = self
        /// How far the formula is from the target with `x` in the input, or
        /// nil where it is not a number.
        func miss(_ x: Double) -> Double? {
            guard x.isFinite else { return nil }
            trial.sheets[index][input].value = .number(x)
            trial.recalculate()
            guard case .number(let value) = trial.sheets[index][formula].value, value.isFinite else { return nil }
            return value - target
        }

        let tolerance = 1e-9 * max(1, abs(target))
        guard var missed = miss(start) else { throw .notAFormula }
        var x = start
        var best = (x: x, miss: missed)
        // Two inputs the answer lies between, once the miss has changed sign.
        var bracket: (low: Double, lowMiss: Double, high: Double, highMiss: Double)?
        func note(_ x: Double, _ miss: Double, after previous: (x: Double, miss: Double)) {
            if abs(miss) < abs(best.miss) { best = (x, miss) }
            if var current = bracket {
                if (miss < 0) == (current.lowMiss < 0) {
                    (current.low, current.lowMiss) = (x, miss)
                } else {
                    (current.high, current.highMiss) = (x, miss)
                }
                bracket = current
            } else if (miss < 0) != (previous.miss < 0) {
                bracket = (previous.x, previous.miss, x, miss)
            }
        }

        var moved = false
        var step = max(abs(x), 1) * 0.01
        for _ in 0..<200 where abs(best.miss) > tolerance {
            var next: Double?
            if let bracket {
                // The secant's guess where it falls inside, the middle otherwise.
                let span = bracket.high - bracket.low
                let guess = bracket.low - bracket.lowMiss * span / (bracket.highMiss - bracket.lowMiss)
                let inside = min(bracket.low, bracket.high)...max(bracket.low, bracket.high)
                let margin = abs(span) * 0.01
                next = guess.isFinite && inside.contains(guess) && abs(guess - bracket.low) > margin
                    && abs(guess - bracket.high) > margin ? guess : bracket.low + span / 2
                if abs(span) <= 1e-12 * max(1, abs(bracket.low)) { break }
            } else if let ahead = miss(x + step), ahead != missed {
                moved = true
                let previous = (x: x, miss: missed)
                note(x + step, ahead, after: previous)
                if bracket == nil {
                    let slope = (ahead - missed) / step
                    next = x - missed / slope
                    // A step too far to trust: the slope is only local.
                    if let guess = next, abs(guess - x) > 1e6 * max(abs(x), 1) { next = x - missed.sign(as: slope) * step * 10 }
                }
            } else {
                // Flat or undefined here: look further out.
                step *= 4
                if step > 1e12 * max(abs(start), 1) { break }
                continue
            }
            guard let candidate = next else { continue }
            guard let landed = miss(candidate) else {
                // Not a number there: come back halfway.
                if bracket == nil { x = (x + candidate) / 2 } else { break }
                continue
            }
            moved = moved || landed != missed
            note(candidate, landed, after: (x, missed))
            (x, missed) = (candidate, landed)
            step = max(abs(x), 1) * 0.01
        }
        guard moved else { throw .noEffect }

        sheets[index][input].value = .number(best.x)
        recalculate()
        let isFound = abs(best.miss) <= 1e-6 * max(1, abs(target))
        return GoalSeekResult(isFound: isFound, input: best.x, value: best.miss + target)
    }
}

private extension Double {
    /// This number's size with the sign `other` has.
    func sign(as other: Double) -> Double { other < 0 ? -self : self }
}
