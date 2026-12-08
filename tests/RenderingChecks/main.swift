import Foundation
import CoreGraphics

func require(_ value: @autoclosure () -> Bool, _ label: String) {
    guard value() else { fatalError(label) }
}
let grid = RenderTileGrid(width: 600, height: 600)!
require(grid.tiles(intersecting: CGRect(x: 0, y: 0, width: 256, height: 256)) == [.init(x: 0, y: 0)], "half-open edges")
require(grid.rect(for: .init(x: 2, y: 2)) == CGRect(x: 512, y: 512, width: 88, height: 88), "partial tile")
require(grid.tiles(intersecting: CGRect(x: -10, y: -10, width: 5, height: 5)).isEmpty, "outside")
require(grid.changed(from: CGRect(x: 1, y: 1, width: 2, height: 2),
                     to: CGRect(x: 555, y: 555, width: 2, height: 2), padding: 1).count == 2, "sparse move")
require(grid.changed(from: .infinite, to: nil, padding: 1).count == 9, "invalid geometry conservative fallback")
let page = UUID(), scene = UUID()
let a = RenderTileAddress(page: page, scene: scene, tile: .init(x: 0, y: 0))
let b = RenderTileAddress(page: page, scene: scene, tile: .init(x: 2, y: 2))
var demand = RenderDemand()
require(!demand.hasWork && demand.begin(maxTiles: 2) == nil, "idle")
demand.setVisible([a,b])
let first = demand.begin(maxTiles: 2)!
require(demand.begin(maxTiles: 2) == nil, "single flight")
demand.invalidate([a])
require(demand.complete(first, succeeded: [a,b]) == [b], "stale completion")
let next = demand.begin(maxTiles: 2)!
require(Set(next.versions.keys) == [a], "only changed")
demand.setActive(false)
require(demand.complete(next, succeeded: [a]).isEmpty && !demand.hasWork, "background")
demand.setActive(true)
let resumed = demand.begin(maxTiles: 2)!
require(demand.complete(resumed, succeeded: [a,b]) == [a,b], "resume")
require(!demand.hasWork, "restored idle")
demand.setVisible([b])
demand.invalidate([a])
require(!demand.hasWork, "no offscreen work")
demand.setVisible([a,b])
let returned = demand.begin(maxTiles: 2)!
require(Set(returned.versions.keys) == [a], "rebuild returning tile")
require(demand.complete(returned, succeeded: []).isEmpty && demand.hasWork, "failed work retained")
print("PASS: M02 tile planning, sparse invalidation, visibility and generation barriers")
