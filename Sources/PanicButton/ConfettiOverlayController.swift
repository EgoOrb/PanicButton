import AppKit
import QuartzCore

@MainActor
final class ConfettiOverlayController {
    private var overlayWindow: NSWindow?
    private var burstEmitter: CAEmitterLayer?
    private var rainEmitter: CAEmitterLayer?
    private var scheduledWorkItems: [DispatchWorkItem] = []

    func showConfetti(on screen: NSScreen? = nil, anchorPoint: NSPoint? = nil) {
        dismiss()

        guard let targetScreen = screen ?? NSScreen.main ?? NSScreen.screens.first else {
            return
        }

        let screenFrame = targetScreen.frame
        let window = NSWindow(
            contentRect: screenFrame,
            styleMask: [.borderless],
            backing: .buffered,
            defer: false
        )
        window.isOpaque = false
        window.backgroundColor = .clear
        window.hasShadow = false
        window.ignoresMouseEvents = true
        window.level = .screenSaver
        window.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle, .stationary]
        window.isReleasedWhenClosed = false

        let contentView = NSView(frame: NSRect(origin: .zero, size: screenFrame.size))
        contentView.wantsLayer = true
        contentView.layer?.backgroundColor = NSColor.clear.cgColor
        contentView.layer?.masksToBounds = false
        window.contentView = contentView

        guard let rootLayer = contentView.layer else {
            return
        }

        let shapes = Self.makeConfettiShapes()
        let colors: [NSColor] = [
            .systemRed,
            .systemOrange,
            .systemYellow,
            .systemGreen,
            .systemTeal,
            .systemBlue,
            .systemPurple,
            .systemPink
        ]

        // Status-icon burst emitter
        let burstPosition: CGPoint
        if let anchorPoint {
            burstPosition = CGPoint(
                x: anchorPoint.x - screenFrame.minX,
                y: anchorPoint.y - screenFrame.minY
            )
        } else {
            burstPosition = CGPoint(x: screenFrame.width / 2, y: screenFrame.height - 24)
        }

        let burst = CAEmitterLayer()
        burst.emitterPosition = burstPosition
        burst.emitterShape = .point
        burst.emitterCells = Self.makeEmitterCells(
            shapes: shapes,
            colors: colors,
            birthRate: 22,
            lifetime: 3.2,
            lifetimeRange: 0.8,
            velocity: 420,
            velocityRange: 220,
            emissionLongitude: -.pi / 2,
            emissionRange: .pi * 0.85,
            yAcceleration: -520,
            spin: 3.5,
            spinRange: 5.0,
            scale: 1.0,
            scaleRange: 0.35,
            alphaSpeed: -0.25
        )
        rootLayer.addSublayer(burst)
        burstEmitter = burst

        // Top-of-screen rain emitter
        let rain = CAEmitterLayer()
        rain.emitterPosition = CGPoint(x: screenFrame.width / 2, y: screenFrame.height + 10)
        rain.emitterSize = CGSize(width: screenFrame.width, height: 1)
        rain.emitterShape = .line
        rain.emitterCells = Self.makeEmitterCells(
            shapes: shapes,
            colors: colors,
            birthRate: 12,
            lifetime: 3.8,
            lifetimeRange: 0.8,
            velocity: 140,
            velocityRange: 90,
            emissionLongitude: -.pi / 2,
            emissionRange: .pi * 0.3,
            yAcceleration: -300,
            spin: 2.5,
            spinRange: 4.0,
            scale: 1.0,
            scaleRange: 0.35,
            alphaSpeed: -0.2
        )
        rootLayer.addSublayer(rain)
        rainEmitter = rain

        overlayWindow = window
        window.orderFrontRegardless()

        schedule(after: 0.45) { [weak self] in
            self?.burstEmitter?.birthRate = 0
        }
        schedule(after: 1.2) { [weak self] in
            self?.rainEmitter?.birthRate = 0
        }
        schedule(after: 5.0) { [weak self] in
            self?.dismiss()
        }
    }

    func dismiss() {
        for item in scheduledWorkItems {
            item.cancel()
        }
        scheduledWorkItems.removeAll()
        burstEmitter = nil
        rainEmitter = nil
        overlayWindow?.orderOut(nil)
        overlayWindow = nil
    }

    private func schedule(after delay: TimeInterval, action: @escaping @MainActor () -> Void) {
        let workItem = DispatchWorkItem {
            MainActor.assumeIsolated {
                action()
            }
        }
        scheduledWorkItems.append(workItem)
        DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: workItem)
    }

    private static func makeEmitterCells(
        shapes: [CGImage],
        colors: [NSColor],
        birthRate: Float,
        lifetime: Float,
        lifetimeRange: Float,
        velocity: CGFloat,
        velocityRange: CGFloat,
        emissionLongitude: CGFloat,
        emissionRange: CGFloat,
        yAcceleration: CGFloat,
        spin: CGFloat,
        spinRange: CGFloat,
        scale: CGFloat,
        scaleRange: CGFloat,
        alphaSpeed: Float
    ) -> [CAEmitterCell] {
        colors.enumerated().compactMap { index, color in
            guard !shapes.isEmpty else { return nil }
            let cell = CAEmitterCell()
            cell.contents = shapes[index % shapes.count]
            cell.contentsScale = 2.0
            cell.color = color.cgColor
            cell.birthRate = birthRate
            cell.lifetime = lifetime
            cell.lifetimeRange = lifetimeRange
            cell.velocity = velocity
            cell.velocityRange = velocityRange
            cell.emissionLongitude = emissionLongitude
            cell.emissionRange = emissionRange
            cell.yAcceleration = yAcceleration
            cell.spin = spin
            cell.spinRange = spinRange
            cell.scale = scale
            cell.scaleRange = scaleRange
            cell.alphaSpeed = alphaSpeed
            return cell
        }
    }

    private static func makeConfettiShapes() -> [CGImage] {
        var images: [CGImage] = []
        if let ribbon = makeShapeImage(width: 24, height: 12, draw: { ctx, rect in
            ctx.fill(rect)
        }) {
            images.append(ribbon)
        }
        if let circle = makeShapeImage(width: 16, height: 16, draw: { ctx, rect in
            ctx.fillEllipse(in: rect)
        }) {
            images.append(circle)
        }
        if let square = makeShapeImage(width: 16, height: 16, draw: { ctx, rect in
            ctx.fill(rect)
        }) {
            images.append(square)
        }
        return images
    }

    private static func makeShapeImage(
        width: Int,
        height: Int,
        draw: (CGContext, CGRect) -> Void
    ) -> CGImage? {
        guard let context = CGContext(
            data: nil,
            width: width,
            height: height,
            bitsPerComponent: 8,
            bytesPerRow: 0,
            space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else {
            return nil
        }
        context.setFillColor(CGColor(gray: 1.0, alpha: 1.0))
        draw(context, CGRect(x: 0, y: 0, width: width, height: height))
        return context.makeImage()
    }
}
