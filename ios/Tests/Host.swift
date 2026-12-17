#if os(Linux)
// Only the Apple framework boundary is replaced for the Linux store test.
import Foundation
protocol ObservableObject: AnyObject {}
@propertyWrapper struct Published<Value> { var wrappedValue: Value }
final class SkiCentral {
    init(transport: SkiTransport) {}
    enum State { case blocked, disconnected }
    var onLinkState: ((UUID,UInt64?,State)->Void)?
    var onState: ((Int)->Void)?
    var onDeviceInfo: ((SkiDeviceInfo)->Void)?
    func start() { fatalError("Hardware unavailable") }
    func stop() {}
    func setSide(_ side: SkiSide,for id: UInt64) throws {}
    func capture(_ face: SkiCalibrationFace,for id: UInt64) throws {}
}
#endif
