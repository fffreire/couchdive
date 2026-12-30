import CoreGraphics
import Foundation

public struct MotionSample: Equatable, Sendable {
    public let point: CGPoint
    /// Seconds to wait before moving here.
    public let delay: Double
}

/// Pointer movement that looks like a hand did it: a curved path (cubic Bezier), a slow start and stop
/// (minimum-jerk timing), a duration that grows with distance and shrinks with target size (Fitts's law),
/// a little tremor, and sometimes an overshoot that gets corrected.
///
/// Follows Adarsh S, Venkateshan and Suresh (IJIRT 183343, 2025), except for speed: their formula only
/// speeds up, so minimum-jerk timing provides the slowdown their text describes.
public struct HumanMotion<Random: RandomNumberGenerator> {
    public var random: Random

    public init(random: Random) { self.random = random }

    /// A random spot anywhere on the control. Avoids the dead centre, the outer edge and the
    /// corners, where a click on a rounded button would miss.
    public mutating func clickPoint(in rect: CGRect) -> CGPoint {
        let halfWidth = rect.width / 2 - min(3, rect.width * 0.15)
        let halfHeight = rect.height / 2 - min(3, rect.height * 0.15)
        guard halfWidth > 0.5, halfHeight > 0.5 else { return CGPoint(x: rect.midX, y: rect.midY) }
        while true {
            let x = uniform(-1, 1), y = uniform(-1, 1)
            let insideRoundedShape = pow(abs(x), 4) + pow(abs(y), 4) <= 1
            let deadCentre = abs(x) < 0.08 && abs(y) < 0.08
            if insideRoundedShape && !deadCentre {
                return CGPoint(x: rect.midX + x * halfWidth, y: rect.midY + y * halfHeight)
            }
        }
    }

    public mutating func path(from start: CGPoint, to end: CGPoint, targetSize: CGSize) -> [MotionSample] {
        let distance = hypot(end.x - start.x, end.y - start.y)
        guard distance > 1 else { return [MotionSample(point: end, delay: 0.01)] }
        let width = max(4, Self.width(of: targetSize, alongX: end.x - start.x, y: end.y - start.y))
        let duration = duration(distance: distance, width: width)

        guard distance > 350, uniform(0, 1) < 0.35 else {
            return stroke(from: start, to: end, duration: duration)
        }
        let past = uniform(0.02, 0.05)
        let sideways = distance * uniform(-0.015, 0.015)
        let dx = (end.x - start.x) / distance, dy = (end.y - start.y) / distance
        let overshoot = CGPoint(x: end.x + dx * distance * past - dy * sideways,
                                y: end.y + dy * distance * past + dx * sideways)
        var samples = stroke(from: start, to: overshoot, duration: duration)
        var correction = stroke(from: overshoot, to: end, duration: uniform(0.12, 0.22))
        correction[0] = MotionSample(point: correction[0].point, delay: uniform(0.04, 0.1))
        samples += correction
        return samples
    }

    /// The hesitation between arriving on a control and pressing it. Different every time.
    /// Menus and dropdowns get a longer look.
    public mutating func pauseBeforeClick(onMenu: Bool = false) -> Double {
        logNormal(median: onMenu ? 0.26 : 0.13, spread: 0.45, within: 0.05...0.8)
    }
    /// How long the button stays down.
    public mutating func holdTime() -> Double { logNormal(median: 0.08, spread: 0.25, within: 0.045...0.16) }
    /// The gap between two actions.
    public mutating func pauseBetweenActions() -> Double { logNormal(median: 0.28, spread: 0.5, within: 0.1...1.2) }
    /// The gap between two key presses. Long text is typed faster so nobody has to watch it.
    public mutating func keyDelay(textLength: Int) -> Double {
        logNormal(median: textLength > 120 ? 0.008 : 0.035, spread: 0.4, within: 0.003...0.15)
    }

    mutating func duration(distance: Double, width: Double) -> Double {
        let difficulty = log2(distance / width + 1)
        return min(1.6, max(0.12, (0.1 + 0.15 * difficulty) * uniform(0.85, 1.15)))
    }

    /// How wide the target is in the direction the pointer arrives from.
    static func width(of size: CGSize, alongX dx: Double, y dy: Double) -> Double {
        let distance = hypot(dx, dy)
        return min(dx == 0 ? .infinity : size.width * distance / abs(dx), dy == 0 ? .infinity : size.height * distance / abs(dy))
    }

    private mutating func stroke(from start: CGPoint, to end: CGPoint, duration: Double) -> [MotionSample] {
        let dx = end.x - start.x, dy = end.y - start.y
        let bend = uniform(0.03, 0.14) * (uniform(0, 1) < 0.5 ? -1 : 1)
        let c1 = control(start, dx, dy, along: uniform(0.2, 0.4), bend: bend)
        let c2 = control(start, dx, dy, along: uniform(0.6, 0.85), bend: bend * uniform(0.3, 1))
        let count = max(3, Int(duration * 120))
        let tremor = min(2.5, hypot(dx, dy) / 150)
        var driftX = 0.0, driftY = 0.0
        var samples: [MotionSample] = []
        samples.reserveCapacity(count)
        for i in 1...count {
            let time = Double(i) / Double(count)
            let t = time * time * time * (10 - 15 * time + 6 * time * time)
            let u = 1 - t
            let fade = sin(.pi * time) * tremor
            // Each wobble leans on the last one, so it drifts like a hand instead of buzzing.
            driftX = 0.7 * driftX + 0.3 * uniform(-1, 1)
            driftY = 0.7 * driftY + 0.3 * uniform(-1, 1)
            let x = u*u*u*start.x + 3*u*u*t*c1.x + 3*u*t*t*c2.x + t*t*t*end.x + driftX * fade
            let y = u*u*u*start.y + 3*u*u*t*c1.y + 3*u*t*t*c2.y + t*t*t*end.y + driftY * fade
            samples.append(MotionSample(point: i == count ? end : CGPoint(x: x, y: y), delay: duration / Double(count)))
        }
        return samples
    }

    private func control(_ start: CGPoint, _ dx: Double, _ dy: Double, along: Double, bend: Double) -> CGPoint {
        CGPoint(x: start.x + dx * along - dy * bend, y: start.y + dy * along + dx * bend)
    }

    private mutating func uniform(_ low: Double, _ high: Double) -> Double {
        Double.random(in: low...high, using: &random)
    }

    private mutating func logNormal(median: Double, spread: Double, within range: ClosedRange<Double>) -> Double {
        let gaussian = sqrt(-2 * log(uniform(1e-9, 1))) * cos(2 * .pi * uniform(0, 1))
        return min(range.upperBound, max(range.lowerBound, median * exp(spread * gaussian)))
    }
}
