//
//  SettingsView.swift
//  Notes
//
//  The two switches a person has over the command-line tool.
//

import SwiftUI

struct SettingsView: View {
    @Bindable var settings: CommandLineSettings

    var body: some View {
        Form {
            Toggle("Command-line tool", isOn: $settings.isToolEnabled)
            Toggle("Allow the tool to add notes", isOn: $settings.allowsAdding)
                .disabled(!settings.isToolEnabled)
        }
        .formStyle(.grouped)
        .frame(width: 360)
    }
}
