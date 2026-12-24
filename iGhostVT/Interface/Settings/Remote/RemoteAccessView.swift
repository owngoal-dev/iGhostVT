import SwiftUI

/// Formats a device as `name @address` with the address dimmed.
struct DeviceNameText: View {
    let name: String
    let address: String?
    var addressColor: Color = .secondary

    var body: some View {
        if let address {
            Text(verbatim: name) + Text(verbatim: " @\(address)").foregroundColor(addressColor)
        } else {
            Text(verbatim: name)
        }
    }
}
