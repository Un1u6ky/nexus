import NexusFeatureMenu
import SwiftUI

struct PageCustomizationView: View {
    @ObservedObject var model: AppModel

    var body: some View {
        Group {
            Section {
                Toggle("Devices", isOn: .constant(true))
                    .disabled(true)
            } footer: {
                Text("Choose the pages and features shown in the Nexus window.")
                    .foregroundStyle(.secondary)
            }

            ForEach(AppSection.allCases.filter { $0 != .devices && $0 != .settings }, id: \.self) { section in
                Section {
                    Toggle(LocalizedStringKey(section.rawValue), isOn: Binding(
                        get: { model.pageVisibility.shows(section) },
                        set: { enabled in model.customizePages { $0.setSection(section, enabled: enabled) } }
                    ))
                    .fontWeight(.semibold)

                    ForEach(section.tabs, id: \.title) { tab in
                        if tab.areas.count > 1 {
                            Text(LocalizedStringKey(tab.title))
                                .foregroundStyle(.secondary)
                                .padding(.leading, 14)
                        }
                        ForEach(tab.areas) { area in
                            let title = area == .virtualDisplay ? area.rawValue : (tab.areas.count == 1 ? tab.title : area.innerTitle)
                            Toggle(LocalizedStringKey(title), isOn: Binding(
                                get: { model.pageVisibility.pageEnabled(area) },
                                set: { enabled in model.customizePages { $0.setPage(area, enabled: enabled) } }
                            ))
                            .padding(.leading, tab.areas.count == 1 ? 14 : 28)
                            .disabled(!model.pageVisibility.sectionEnabled(section))
                        }
                    }
                }
            }
        }
        .toggleStyle(.switch)
    }
}
