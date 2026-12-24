import SwiftUI

struct CoreGroupReadings: View {
    let cpu: MacReading.CPU

    var body: some View {
        ForEach(cpu.groups) { group in
            HStack {
                Text("\(group.name) · \(group.indices.count) cores").foregroundStyle(.secondary)
                    .lineLimit(1).minimumScaleFactor(0.8)
                Spacer()
                Text(MacReading.percent(group.load(cpu))).monospacedDigit().fontWeight(.medium)
            }
            .font(.callout)
            .help("Logical processors " + group.indices.map { String($0 + 1) }.joined(separator: ", "))
            .accessibilityElement(children: .combine)
        }
    }
}

struct DeviceRateList: View {
    let devices: [MacReading.DeviceRate]
    let network: Bool
    var selected: String?
    @UpkeepState private var expanded = true
    @UpkeepState private var showAll = false

    private var visible: [MacReading.DeviceRate] {
        guard devices.count > 2, !showAll else { return devices }
        return devices.filter { item in
            item.name == selected || (item.rates?.incoming ?? 0) > 0 || (item.rates?.outgoing ?? 0) > 0
        }
    }

    var body: some View {
        if !devices.isEmpty {
            DisclosureGroup(isExpanded: $expanded) {
                VStack(alignment: .leading, spacing: 8) {
                    HStack {
                        Text(network ? "Interface" : "Device")
                        Spacer()
                        Text(network ? "Down" : "Read").frame(width: 82, alignment: .trailing)
                        Text(network ? "Up" : "Write").frame(width: 82, alignment: .trailing)
                    }.font(.caption).foregroundStyle(.secondary)
                    let items = visible
                    if items.isEmpty {
                        Text(devices.allSatisfy { $0.rates == nil } ? "Measuring activity…" : "No activity this interval")
                            .font(.callout).foregroundStyle(.secondary)
                    }
                    ForEach(items) { device in
                        HStack {
                            Text(device.name).lineLimit(1).truncationMode(.tail)
                                .frame(maxWidth: .infinity, alignment: .leading)
                            Text(MacReading.rate(device.rates?.incoming)).frame(width: 82, alignment: .trailing)
                            Text(MacReading.rate(device.rates?.outgoing)).frame(width: 82, alignment: .trailing)
                        }
                        .monospacedDigit().font(.callout).lineLimit(1).minimumScaleFactor(0.8)
                        .help(device.name).accessibilityElement(children: .combine)
                    }
                    if devices.count > 2 {
                        Button(showAll ? "Hide idle devices" : "Show all \(devices.count) \(network ? "interfaces" : "devices")") {
                            showAll.toggle()
                        }.buttonStyle(.link).font(.caption)
                    }
                    if network {
                        Text("The chart follows your chosen connection. A tunnel and its network can carry the same traffic.")
                            .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                    } else if devices.contains(where: { $0.name.localizedCaseInsensitiveContains("disk image") }) {
                        Text("Activity on a disk image can also appear on its host drive.")
                            .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                    }
                }.padding(.top, 5)
            } label: {
                Text(network ? "Network interfaces" : "Storage devices").fontWeight(.medium)
            }
        }
    }
}

struct AccessoryBatteries: View {
    let items: [MacReading.Accessory]
    var body: some View {
        VStack(alignment: .leading, spacing: 7) {
            Label("Bluetooth batteries", systemImage: "headphones").font(.headline)
            ForEach(items) { item in
                HStack {
                    Text(item.name).lineLimit(1).truncationMode(.middle)
                    Spacer()
                    Text(MacReading.percent(item.fraction)).monospacedDigit()
                }.accessibilityElement(children: .combine)
            }
            Text(items.isEmpty ? "No connected Bluetooth accessories are reporting a battery level to macOS." :
                    "The menu shows the lowest reported charge.")
                .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        }
    }
}
