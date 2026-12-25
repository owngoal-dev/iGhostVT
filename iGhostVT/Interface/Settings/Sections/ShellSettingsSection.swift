//
//  ShellSettingsSection.swift
//  iGhostVT
//

import SwiftUI

/// Owns default-shell picker state, menu wiring, and custom-path editing across iOS and Mac.
struct ShellPicker<MenuLabel: View, Content: View>: View {
    /// Read by the daemon when spawning shells; empty means let the daemon pick.
    @AppStorage("Shell.path") private var shellPath = ""
    @State private var availableShellPaths: [String]?
    @State private var isEditingCustomShell = false
    @FocusState private var shellPathIsFocused: Bool

    @ViewBuilder let menuLabel: (String) -> MenuLabel
    @ViewBuilder let content: (_ menu: ShellPickerMenu<MenuLabel>, _ customField: ShellCustomPathField?) -> Content

    private var isCustomShell: Bool {
        if isEditingCustomShell {
            return true
        }
        guard let availableShellPaths, !shellPath.isEmpty else { return false }
        return !availableShellPaths.contains(shellPath)
    }

    var body: some View {
        let menu = ShellPickerMenu(
            shellPath: $shellPath,
            available: availableShellPaths ?? [],
            isCustom: isCustomShell,
            onChoose: {
                isEditingCustomShell = false
                shellPathIsFocused = false
            },
            onCustom: {
                isEditingCustomShell = true
                DispatchQueue.main.async {
                    shellPathIsFocused = true
                }
            },
            label: menuLabel,
        )
        let customField = isCustomShell
            ? ShellCustomPathField(shellPath: $shellPath, isFocused: $shellPathIsFocused)
            : nil
        content(menu, customField)
            .onAppear {
                Self.loadAvailable { availableShellPaths = $0 }
            }
            // Left empty on blur, close the field so the menu reads Automatic again.
            .onChange(of: shellPathIsFocused) { focused in
                if !focused, shellPath.isEmpty {
                    isEditingCustomShell = false
                }
            }
    }

    private static func loadAvailable(_ apply: @escaping @MainActor ([String]) -> Void) {
        XPCDaemonTransport.listShells { shells in
            guard let shells else { return }
            Task { @MainActor in
                apply(shells.paths)
            }
        }
    }
}

/// Shell selection menu using Buttons rather than a Picker, since Catalyst renders a Picker inside a Menu as a submenu.
struct ShellPickerMenu<MenuLabel: View>: View {
    @Binding var shellPath: String
    let available: [String]
    let isCustom: Bool
    let onChoose: () -> Void
    let onCustom: () -> Void
    @ViewBuilder let label: (String) -> MenuLabel

    private var title: String {
        if isCustom {
            return String(localized: "Custom")
        }
        return shellPath.isEmpty ? String(localized: "Automatic") : shellPath
    }

    var body: some View {
        Menu {
            choice(String(localized: "Automatic"), path: "", isChecked: !isCustom && shellPath.isEmpty)
            Divider()
            ForEach(available, id: \.self) { path in
                choice(path, path: path, isChecked: !isCustom && shellPath == path)
            }
            Divider()
            Button(action: onCustom) {
                if isCustom {
                    Label("Custom…", systemImage: "checkmark")
                } else {
                    Text("Custom…")
                }
            }
        } label: {
            label(title)
        }
        .accessibilityLabel("Default Shell")
        .accessibilityValue(title)
    }

    private func choice(_ title: String, path: String, isChecked: Bool) -> some View {
        Button {
            shellPath = path
            onChoose()
        } label: {
            if isChecked {
                Label(title, systemImage: "checkmark")
            } else {
                Text(verbatim: title)
            }
        }
    }
}

struct ShellCustomPathField: View {
    @Binding var shellPath: String
    var isFocused: FocusState<Bool>.Binding

    var body: some View {
        TextField("Custom Path", text: $shellPath)
            .focused(isFocused)
            #if !targetEnvironment(macCatalyst)
                .keyboardType(.asciiCapable)
            #endif
            .textInputAutocapitalization(.never)
            .disableAutocorrection(true)
    }
}
