import SwiftUI
import PencilKit

/// ni mutation du modèle. Disque plein pour l'encre, anneau vide pour la gomme.
@MainActor
final class PencilHoverCursorView: UIView {
    private let disk = CAShapeLayer()

    override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = .clear
        isUserInteractionEnabled = false
        isAccessibilityElement = false
        clipsToBounds = true
        layer.zPosition = 50
        disk.strokeColor = nil
        disk.lineWidth = 0
        disk.fillColor = UIColor.clear.cgColor
        disk.actions = ["path": NSNull(), "position": NSNull(), "bounds": NSNull(), "fillColor": NSNull(), "strokeColor": NSNull(), "lineWidth": NSNull(), "opacity": NSNull()]
        layer.addSublayer(disk)
        isHidden = true
    }

    required init?(coder: NSCoder) { fatalError() }

    func display(at point: CGPoint, diameter: CGFloat, tint: UIColor, outlined: Bool = false) {
        let d = max(0.5, diameter)
        // Le bord EXTERNE de l'anneau est exactement le diamètre effacé.
        let line = outlined ? min(0.85, d / 3) : 0
        let rect = CGRect(x: point.x - d / 2, y: point.y - d / 2, width: d, height: d)
            .insetBy(dx: line / 2, dy: line / 2)
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        disk.path = UIBezierPath(ovalIn: rect).cgPath
        disk.fillColor = outlined ? UIColor.clear.cgColor : tint.cgColor
        disk.strokeColor = outlined ? tint.cgColor : nil
        disk.lineWidth = line
        isHidden = false
        CATransaction.commit()
    }
}

