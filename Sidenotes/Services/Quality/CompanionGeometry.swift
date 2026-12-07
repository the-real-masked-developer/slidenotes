import Foundation
import CoreGraphics

/// Compagnon : la marche « chenille arpenteuse » du trombone déplié (règles testées en CI).
/// Un pas : la queue avance (le corps fait une bosse), puis la tête avance (le corps se remet à plat).
/// `steps` pas à l'aller, puis demi-tour et autant au retour : il revient exactement à sa place.
enum InchwormMath {
    private static func ease(_ q: Double) -> Double { q * q * (3 - 2 * q) }

    /// Queue et tête (abscisses) pendant l'aller, après `t` pas (corps de longueur `length`, pas de `step`).
    static func forward(_ t: Double, length: Double, step: Double) -> (tail: Double, head: Double) {
        let tt: Double = max(t, 0)
        let k: Double = floor(tt)
        let p: Double = tt - k
        if p < 0.5 {
            let span: Double = length - step * ease(p / 0.5)
            let head: Double = k * step + length / 2
            return (head - span, head)
        }
        let span: Double = length - step + step * ease((p - 0.5) / 0.5)
        let tail: Double = k * step + step - length / 2
        return (tail, tail + span)
    }

    /// Position complète : aller (t de 0 à steps), puis retour (t de steps à 2 × steps), et hauteur de la bosse.
    static func pose(t: Double, length: Double, step: Double, steps: Int) -> (tail: Double, head: Double, hump: Double) {
        let n: Double = Double(steps)
        let tt: Double = min(max(t, 0), 2 * n)
        var tail: Double
        var head: Double
        if tt <= n {
            let f = forward(tt, length: length, step: step)
            tail = f.tail; head = f.head
        } else {
            // Demi-tour : même marche, en miroir ; la tête est maintenant à gauche.
            let f = forward(tt - n, length: length, step: step)
            tail = n * step - f.tail; head = n * step - f.head
        }
        let span: Double = abs(head - tail)
        let hump: Double = 0.5 * max(length * length - span * span, 0).squareRoot()
        return (tail, head, hump)
    }
}

/// Le fil du trombone (boîte 28 × 60, comme `PaperclipWire`) : lignes et quarts de cercle, du bout intérieur A
/// au bout extérieur B. Sert à le déplier pour de vrai (figure « chenille »).
enum PaperclipGeometry {
    private enum Piece {
        case line(CGPoint, CGPoint)
        case arc(CGPoint, Double, Double, Double)      // centre, rayon, angle de départ, angle d'arrivée (y vers le bas)
    }
    private static let pieces: [Piece] = [
        .line(CGPoint(x: 11, y: 42), CGPoint(x: 11, y: 17)),
        .arc(CGPoint(x: 15, y: 17), 4, Double.pi, 1.5 * Double.pi),
        .arc(CGPoint(x: 15, y: 17), 4, 1.5 * Double.pi, 2 * Double.pi),
        .line(CGPoint(x: 19, y: 17), CGPoint(x: 19, y: 50)),
        .arc(CGPoint(x: 11.5, y: 50), 7.5, 0, 0.5 * Double.pi),
        .arc(CGPoint(x: 11.5, y: 50), 7.5, 0.5 * Double.pi, Double.pi),
        .line(CGPoint(x: 4, y: 50), CGPoint(x: 4, y: 12)),
        .arc(CGPoint(x: 14, y: 12), 10, Double.pi, 1.5 * Double.pi),
        .arc(CGPoint(x: 14, y: 12), 10, 1.5 * Double.pi, 2 * Double.pi),
        .line(CGPoint(x: 24, y: 12), CGPoint(x: 24, y: 36))
    ]

    private static func length(_ p: Piece) -> Double {
        switch p {
        case .line(let a, let b):
            let dx = Double(b.x - a.x), dy = Double(b.y - a.y)
            return (dx * dx + dy * dy).squareRoot()
        case .arc(_, let r, let a0, let a1):
            return r * abs(a1 - a0)
        }
    }

    private static func point(_ p: Piece, _ f: Double) -> CGPoint {
        switch p {
        case .line(let a, let b):
            return CGPoint(x: Double(a.x) + Double(b.x - a.x) * f, y: Double(a.y) + Double(b.y - a.y) * f)
        case .arc(let c, let r, let a0, let a1):
            let a: Double = a0 + (a1 - a0) * f
            return CGPoint(x: Double(c.x) + r * cos(a), y: Double(c.y) + r * sin(a))
        }
    }

    /// Longueur totale du fil (unités de la boîte).
    static var totalLength: Double { pieces.reduce(0) { $0 + length($1) } }

    /// `count + 1` points également espacés le long du fil, de A à B.
    static func points(count: Int) -> [CGPoint] {
        let lengths: [Double] = pieces.map { length($0) }
        let total: Double = lengths.reduce(0, +)
        var out: [CGPoint] = []
        for k in 0...max(count, 1) {
            var d: Double = total * Double(k) / Double(max(count, 1))
            var i = 0
            while i < pieces.count - 1 && d > lengths[i] { d -= lengths[i]; i += 1 }
            out.append(point(pieces[i], min(d / lengths[i], 1)))
        }
        return out
    }
}

/// Le trombone se déplie : il bascule sur le côté (le bout B se pose au sol), puis se déroule depuis B, à plat le long
/// du sol, comme un tapis. Les longueurs entre les points sont gardées (le fil ne s'étire pas), à l'échelle près.
enum WireUnfold {
    private static func smooth(_ q: Double) -> Double {
        let x: Double = min(max(q, 0), 1)
        return x * x * (3 - 2 * x)
    }
    private static func wrap(_ a: Double) -> Double {
        var x: Double = a
        while x > Double.pi { x -= 2 * Double.pi }
        while x < -Double.pi { x += 2 * Double.pi }
        return x
    }

    /// Fil au temps `u` (0 = trombone d'origine, 1 = à plat au sol), points de A à B.
    /// - base : le trombone (points de A à B, y vers le bas), posé sur le sol (son point le plus bas).
    /// - flatLength : longueur une fois à plat ; startX : abscisse du bout B une fois à plat (A est à droite).
    static func chain(_ base: [CGPoint], u: Double, flatLength: Double, startX: Double) -> [CGPoint] {
        guard base.count >= 3 else { return base }
        let rev: [CGPoint] = Array(base.reversed())          // on part du bout B
        let m: Int = rev.count - 1
        var lengths: [Double] = []
        var angles: [Double] = []
        for i in 0..<m {
            let dx: Double = Double(rev[i + 1].x - rev[i].x), dy: Double = Double(rev[i + 1].y - rev[i].y)
            lengths.append((dx * dx + dy * dy).squareRoot())
            angles.append(atan2(dy, dx))
        }
        let total: Double = lengths.reduce(0, +)
        let e: Double = smooth(u)
        let k: Double = 1 + (flatLength / max(total, 1e-9) - 1) * e
        let tip: Double = 0.3, spread: Double = 0.7
        // 1. Il bascule vers la droite : le premier morceau (depuis B) devient horizontal, posé au sol.
        let start: Double = angles[0] + wrap(0 - angles[0]) * smooth(u / tip)
        // 2. Il se déroule depuis B : chaque pli se défait l'un après l'autre.
        let u2: Double = min(max((u - tip * 0.8) / (1 - tip * 0.8), 0), 1)
        var dirs: [Double] = [start]
        for i in 1..<m {
            let w: Double = Double(i) / Double(m)
            let a: Double = smooth(u2 * (1 + spread) - spread * w)
            dirs.append(dirs[i - 1] + wrap(angles[i] - angles[i - 1]) * (1 - a))
        }
        var q: [CGPoint] = [CGPoint(x: 0, y: 0)]
        for i in 0..<m {
            let p = q[i]
            q.append(CGPoint(x: Double(p.x) + lengths[i] * k * cos(dirs[i]), y: Double(p.y) + lengths[i] * k * sin(dirs[i])))
        }
        // Toujours posé sur le sol ; le bout B glisse jusqu'à sa place.
        let ground: Double = Double(base.map { $0.y }.max() ?? 0)
        let lowest: Double = Double(q.map { $0.y }.max() ?? 0)
        let tx: Double = Double(rev[0].x) + (startX - Double(rev[0].x)) * e
        let ty: Double = ground - lowest
        return Array(q.map { CGPoint(x: Double($0.x) + tx, y: Double($0.y) + ty) }.reversed())
    }
}

/// Compagnon, figure « yoga » (salut au soleil) : pose du corps et des petits bras à chaque étape, interpolées entre
/// les étapes (règles testées en CI). Repère du trombone dessiné (31 × 66), y vers le bas ; angles en degrés.
/// Angles « déroulés » (au-delà de ±180°) : entre deux poses, les bras passent par les côtés, comme un vrai salut.
enum YogaPoses {
    struct Frame {
        let rotation: Double        // inclinaison du corps (degrés, vers l'avant si positif)
        let stretch: Double         // étirement vers le haut
        let leftAngle: Double, leftLength: Double
        let rightAngle: Double, rightLength: Double
    }
    static let leftShoulder = CGPoint(x: 4.5, y: 22)
    static let rightShoulder = CGPoint(x: 26.5, y: 22)

    /// 0 tapis roulé dans les mains · 1 penché pour le poser · 2 il le pousse · 3 mains jointes · 4 bras vers le ciel ·
    /// 5 pince avant · 6 dos plat · 7 pince avant · 8 bras vers le ciel · 9 mains jointes · 10 petit salut ·
    /// 11 mains jointes · 12 bras relâchés.
    static let frames: [Frame] = [
        Frame(rotation: 0, stretch: 1, leftAngle: 65.4, leftLength: 26.4, rightAngle: 114.6, rightLength: 26.4),
        Frame(rotation: 35, stretch: 1, leftAngle: 65.4, leftLength: 26.4, rightAngle: 114.6, rightLength: 26.4),
        Frame(rotation: 0, stretch: 1, leftAngle: 61.2, leftLength: 22.8, rightAngle: 118.8, rightLength: 22.8),
        Frame(rotation: 0, stretch: 1, leftAngle: 39.3, leftLength: 14.2, rightAngle: 140.7, rightLength: 14.2),
        Frame(rotation: -10, stretch: 1.08, leftAngle: -69.9, leftLength: 32, rightAngle: 249.9, rightLength: 32),
        Frame(rotation: 70, stretch: 1, leftAngle: -265, leftLength: 26, rightAngle: 445, rightLength: 26),
        Frame(rotation: 40, stretch: 1, leftAngle: -280, leftLength: 20, rightAngle: 460, rightLength: 20),
        Frame(rotation: 70, stretch: 1, leftAngle: -265, leftLength: 26, rightAngle: 445, rightLength: 26),
        Frame(rotation: -10, stretch: 1.08, leftAngle: -69.9, leftLength: 32, rightAngle: 249.9, rightLength: 32),
        Frame(rotation: 0, stretch: 1, leftAngle: 39.3, leftLength: 14.2, rightAngle: 140.7, rightLength: 14.2),
        Frame(rotation: 14, stretch: 1, leftAngle: 39.3, leftLength: 14.2, rightAngle: 140.7, rightLength: 14.2),
        Frame(rotation: 0, stretch: 1, leftAngle: 39.3, leftLength: 14.2, rightAngle: 140.7, rightLength: 14.2),
        Frame(rotation: 0, stretch: 1, leftAngle: 100, leftLength: 14, rightAngle: 80, rightLength: 14)
    ]

    /// Pose à l'étape `step` (fractionnaire : entre deux étapes), bornée aux étapes existantes.
    static func frame(at step: Double) -> Frame {
        let last: Double = Double(frames.count - 1)
        let s: Double = min(max(step, 0), last)
        let i: Int = min(Int(s.rounded(.down)), frames.count - 2)
        let t: Double = s - Double(i)
        let a = frames[i], b = frames[i + 1]
        func mix(_ x: Double, _ y: Double) -> Double { x + (y - x) * t }
        return Frame(rotation: mix(a.rotation, b.rotation), stretch: mix(a.stretch, b.stretch),
                     leftAngle: mix(a.leftAngle, b.leftAngle), leftLength: mix(a.leftLength, b.leftLength),
                     rightAngle: mix(a.rightAngle, b.rightAngle), rightLength: mix(a.rightLength, b.rightLength))
    }

    static func reach(from shoulder: CGPoint, angle: Double, length: Double) -> CGPoint {
        let r: Double = angle * Double.pi / 180
        return CGPoint(x: Double(shoulder.x) + length * cos(r), y: Double(shoulder.y) + length * sin(r))
    }

    /// Mains gauche et droite à l'étape `step`.
    static func hands(at step: Double) -> (left: CGPoint, right: CGPoint) {
        let f = frame(at: step)
        return (reach(from: leftShoulder, angle: f.leftAngle, length: f.leftLength),
                reach(from: rightShoulder, angle: f.rightAngle, length: f.rightLength))
    }
}

