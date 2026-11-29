// Bluetooth LE look-around for a new light (the CoolLED panel first): lists what's advertising,
// and with a name, connects and prints its services and characteristics (what can be written).
//   swiftc -O -o scan scan.swift -Xlinker -sectcreate -Xlinker __TEXT -Xlinker __info_plist -Xlinker Info.plist
//   ./scan                                            (15 s of everything nearby)
//   ./scan CoolLED                                    (connect to the first name containing it)
import CoreBluetooth
import Foundation

final class Scan: NSObject, CBCentralManagerDelegate, CBPeripheralDelegate {
    let want: String?
    var central: CBCentralManager!
    var seen: [UUID: String] = [:]
    var target: CBPeripheral?

    init(want: String?) {
        self.want = want
        super.init()
        central = CBCentralManager(delegate: self, queue: nil)
    }

    func centralManagerDidUpdateState(_ c: CBCentralManager) {
        guard c.state == .poweredOn else { print("Bluetooth: \(c.state.rawValue) (4 off, 3 not allowed)"); return }
        c.scanForPeripherals(withServices: nil, options: [CBCentralManagerScanOptionAllowDuplicatesKey: false])
    }

    func centralManager(_ c: CBCentralManager, didDiscover p: CBPeripheral, advertisementData ad: [String: Any], rssi: NSNumber) {
        let name = p.name ?? ad[CBAdvertisementDataLocalNameKey] as? String ?? ""
        guard seen[p.identifier] == nil else { return }
        seen[p.identifier] = name
        let services = (ad[CBAdvertisementDataServiceUUIDsKey] as? [CBUUID] ?? []).map(\.uuidString).joined(separator: ",")
        let maker = (ad[CBAdvertisementDataManufacturerDataKey] as? Data).map { $0.map { String(format: "%02x", $0) }.joined() } ?? ""
        print("\(rssi) dBm  \(name.isEmpty ? "(no name)" : name)  services[\(services)]  maker[\(maker)]")
        if let want, target == nil, name.localizedCaseInsensitiveContains(want) {
            target = p
            c.stopScan()
            print("Connecting to \(name)…")
            c.connect(p)
        }
    }

    func centralManager(_ c: CBCentralManager, didConnect p: CBPeripheral) {
        p.delegate = self
        p.discoverServices(nil)
    }
    func centralManager(_ c: CBCentralManager, didFailToConnect p: CBPeripheral, error: Error?) { print("Couldn't connect: \(error?.localizedDescription ?? "?")"); exit(1) }

    func peripheral(_ p: CBPeripheral, didDiscoverServices error: Error?) {
        print("Write size: \(p.maximumWriteValueLength(for: .withoutResponse)) bytes without response, \(p.maximumWriteValueLength(for: .withResponse)) with")
        for s in p.services ?? [] { p.discoverCharacteristics(nil, for: s) }
    }
    func peripheral(_ p: CBPeripheral, didDiscoverCharacteristicsFor s: CBService, error: Error?) {
        print("Service \(s.uuid.uuidString)")
        for ch in s.characteristics ?? [] {
            let props: [(CBCharacteristicProperties, String)] = [(.read, "read"), (.write, "write"), (.writeWithoutResponse, "write-no-reply"), (.notify, "notify"), (.indicate, "indicate")]
            print("  \(ch.uuid.uuidString)  \(props.filter { ch.properties.contains($0.0) }.map(\.1).joined(separator: " "))")
        }
    }
}

let want = CommandLine.arguments.dropFirst().first
let scan = Scan(want: want)
RunLoop.main.run(until: Date().addingTimeInterval(want == nil ? 15 : 30))
