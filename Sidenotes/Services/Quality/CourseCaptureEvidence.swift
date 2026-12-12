import Foundation

/// Positive, distributed gradient evidence linking a low-resolution live ROI to a still crop.
enum CourseStillEvidence {
    static let width = 96, height = 64, count = width * height
    static func score(reference: [UInt8], candidate: [UInt8]) -> Double? {
        guard reference.count >= count, candidate.count >= count else { return nil }
        let w = width, h = height
        var best: Double?
        for dy in [0, -1, 1] { for dx in [0, -1, 1] {
            var ref = 0, observed = 0, agreed = 0, tiles = Set<Int>()
            for y in 2..<(h-2) { for x in 2..<(w-2) {
                let a = y*w+x, b = (y+dy)*w+x+dx
                let ax = Int(reference[a+1])-Int(reference[a-1]), ay = Int(reference[a+w])-Int(reference[a-w])
                let bx = Int(candidate[b+1])-Int(candidate[b-1]), by = Int(candidate[b+w])-Int(candidate[b-w])
                let am = max(abs(ax),abs(ay)), bm = max(abs(bx),abs(by))
                if am >= 18 { ref += 1 }
                if bm >= 18 { observed += 1 }
                guard am >= 18, bm >= 12 else { continue }
                // Direction and sign, not absolute exposure.
                let dot = ax*bx+ay*by
                let norm = Double(ax*ax+ay*ay)*Double(bx*bx+by*by)
                if dot > 0 && Double(dot*dot) >= norm*0.49 {
                    agreed += 1; tiles.insert((y/16)*6+x/16)
                }
            } }
            guard ref >= 45, observed >= 40, agreed >= 40, tiles.count >= 4 else { continue }
            let value = 2*Double(agreed)/Double(ref+observed)
            if value >= 0.43 { best = max(best ?? 0, min(1,value)) }
        } }
        return best
    }
}

/// Geometry and image data must already have been rectified to the same grid.
/// No inference, blending or inpainting: each output pixel has one real source.
enum CourseFusionEvidence {
    struct Plan: Equatable, Sendable {
        let donor: [UInt8] // 1 = second source, 0 = first source
        let repaired: Int
    }
    static func plan(base: [UInt8], donor: [UInt8], baseMask: [UInt8], donorMask: [UInt8], width: Int, height: Int) -> Plan? {
        guard width >= 8, height >= 8, width <= 256, height <= 256 else { return nil }
        let n = width*height
        guard base.count == n, donor.count == n, baseMask.count == n, donorMask.count == n else { return nil }
        var choices = [UInt8](repeating: 0, count: n), differences = [Int]()
        var repaired = 0, baseClear = 0, donorClear = 0
        for i in 0..<n {
            if baseMask[i] == 0 { baseClear += 1 }
            if donorMask[i] == 0 { donorClear += 1 }
            // Refuse to claim full reconstruction when even one cell is hidden in both.
            if baseMask[i] != 0 {
                guard donorMask[i] == 0 else { return nil }
                choices[i] = 1; repaired += 1
            } else if donorMask[i] == 0 { differences.append(Int(base[i])-Int(donor[i])) }
        }
        guard repaired >= 4, baseClear*100 >= n*65, donorClear*100 >= n*65,
              differences.count*100 >= n*65 else { return nil }
        let bias = differences.sorted()[differences.count/2]
        guard abs(bias) <= 8 else { return nil }
        let errors = differences.map { abs($0-bias) }
        guard errors.reduce(0,+) <= errors.count*5,
              errors.filter({ $0 > 18 }).count*100 <= errors.count*2 else { return nil }
        // Positive shared texture: a pair of white rectangles is not sufficient.
        var sharedEdges = 0, distributed = Set<Int>()
        for y in 1..<(height-1) { for x in 1..<(width-1) {
            let i = y*width+x, j = i+1, k = i+width
            if [i,j,k].contains(where: { baseMask[$0] != 0 || donorMask[$0] != 0 }) { continue }
            let a = Int(base[j])-Int(base[i]), b = Int(donor[j])-Int(donor[i])
            let c = Int(base[k])-Int(base[i]), d = Int(donor[k])-Int(donor[i])
            if (abs(a)>=20 && abs(a-b)<=10) || (abs(c)>=20 && abs(c-d)<=10) {
                sharedEdges += 1; distributed.insert((y*4/height)*4+x*4/width)
            }
        } }
        guard sharedEdges >= 24, distributed.count >= 4 else { return nil }
        // A seam can be safe only if the donor is clear on both sides, and the
        // common pixels immediately outside the inserted region agree.
        for y in 0..<height { for x in 0..<width {
            let i = y*width+x
            guard choices[i] == 1 else { continue }
            for (dx,dy) in [(-1,0),(1,0),(0,-1),(0,1)] {
                let xx=x+dx, yy=y+dy
                guard xx>=0, xx<width, yy>=0, yy<height else { continue }
                let j=yy*width+xx
                if choices[j] == 0 && (donorMask[j] != 0 || abs(Int(base[j])-Int(donor[j])) > 14) { return nil }
            }
        } }
        return Plan(donor: choices, repaired: repaired)
    }
}

/// Hard upper bound on the cost of the locked-scene geometry search.
enum CourseWorkPolicy {
    static func contourInterval(locked: Bool, seekingBetterView: Bool, constrained: Bool) -> Double {
        if !locked || seekingBetterView { return 1 }
        return constrained ? 6 : 4
    }
}

/// Multi-scale coherent band transitions, including gradual PWM gradients.
/// A static periodic slide design can still be ambiguous; never reconstruct it.
enum CourseBandEvidence {
    static func severity(_ pixels: [UInt8], width: Int, height: Int, mask: [UInt8]? = nil) -> Int {
        guard width >= 8, height >= 8, width <= 4096, height <= 4096, pixels.count == width*height,
              mask.map({ $0.count == CourseStillEvidence.count }) ?? true else { return 0 }
        func visible(_ x: Int, _ y: Int) -> Bool {
            mask?[(y*CourseStillEvidence.height/height)*CourseStillEvidence.width+x*CourseStillEvidence.width/width] == 0 || mask == nil
        }
        func axis(_ transposed: Bool) -> Int {
            let rows = transposed ? width : height, cols = transposed ? height : width
            var best = 0
            for distance in [1, max(2, rows/100), max(4, rows/50)] where distance < rows/3 {
                var previous = 0, alternations = 0
                for r in stride(from: distance, to: rows, by: max(1,distance/2)) {
                    var up=0, down=0, seen=0
                    for c in stride(from: 0, to: cols, by: max(1,cols/96)) {
                        let x=transposed ? r:c, y=transposed ? c:r
                        let xx=transposed ? r-distance:c, yy=transposed ? c:r-distance
                        guard visible(x,y), visible(xx,yy) else { continue }
                        seen += 1
                        let delta=Int(pixels[y*width+x])-Int(pixels[yy*width+xx])
                        if delta >= 9 { up+=1 }; if delta <= -9 { down+=1 }
                    }
                    guard seen >= 12 else { continue }
                    let sign = up*100 >= seen*82 ? 1 : down*100 >= seen*82 ? -1:0
                    if sign != 0 && sign != previous { alternations += 1; previous=sign }
                }
                best=max(best,alternations)
            }
            return best
        }
        return max(axis(false),axis(true))
    }
}
