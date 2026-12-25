//
//  SettingsView.swift
//  TrollFools
//
//  Created by Lessica on 2024/7/28.
//

import SwiftUI

struct SettingsView: View {
    @ObservedObject var app: App
    @Environment(\.presentationMode) private var presentationMode

    @AppStorage var useWeakReference: Bool
    @AppStorage var preferMainExecutable: Bool
    @AppStorage var useFrameworkEnumerationFallback: Bool
    @AppStorage var injectStrategy: InjectorV3.Strategy
    @AppStorage var useAdvancedInjection: Bool
    @AppStorage var useSmartInjection: Bool

    @State private var smartChoicesCount: Int

    init(_ app: App) {
        _app = ObservedObject(wrappedValue: app)
        _useWeakReference = AppStorage(wrappedValue: true, "UseWeakReference-\(app.bid)")
        _preferMainExecutable = AppStorage(wrappedValue: false, "PreferMainExecutable-\(app.bid)")
        _useFrameworkEnumerationFallback = AppStorage(wrappedValue: true, "UseFrameworkEnumerationFallback-\(app.bid)")
        _injectStrategy = AppStorage(wrappedValue: .lexicographic, "InjectStrategy-\(app.bid)")
        _useAdvancedInjection = AppStorage(wrappedValue: false, InjectorV3.advancedInjectionStorageKey(for: app.bid))
        _useSmartInjection = AppStorage(wrappedValue: true, InjectorV3.smartInjectionStorageKey(for: app.bid))
        _smartChoicesCount = State(initialValue: InjectorV3.smartHostPreferences(bid: app.bid).count)
    }

    private var isUsingDefaults: Bool {
        useWeakReference == true &&
            preferMainExecutable == false &&
            useFrameworkEnumerationFallback == true &&
            injectStrategy == .lexicographic &&
            useAdvancedInjection == false &&
            useSmartInjection == true
    }

    var body: some View {
        NavigationView {
            Form {
                Section {
                    HStack(spacing: 12) {
                        if let image = app.alternateIcon ?? app.icon {
                            Image(uiImage: image)
                                .resizable()
                                .frame(width: 36, height: 36)
                                .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                        } else {
                            ZStack {
                                RoundedRectangle(cornerRadius: 8, style: .continuous)
                                    .fill(Color(UIColor.secondarySystemFill))
                                Image(systemName: "app.fill")
                                    .font(.system(size: 18))
                                    .foregroundColor(.secondary)
                            }
                            .frame(width: 36, height: 36)
                        }

                        VStack(alignment: .leading, spacing: 2) {
                            Text(app.name)
                                .font(.headline)
                                .lineLimit(1)
                            Text(app.bid)
                                .font(.caption)
                                .foregroundColor(.secondary)
                                .lineLimit(1)
                        }
                    }
                    .padding(.vertical, 2)
                }

                Section {
                    Toggle(NSLocalizedString("Advanced Injection", comment: ""), isOn: $useAdvancedInjection)
                    if useAdvancedInjection {
                        Toggle(NSLocalizedString("Smart Mode", comment: ""), isOn: $useSmartInjection)
                    }
                } footer: {
                    paddedHeaderFooterText(NSLocalizedString("When enabled, plug-ins default to ProtobufLite. If ProtobufLite3 is present, they default to that instead. Plug-ins that do not need it stay on the main executable. Smart Mode reuses each plug-in’s first choice next time without asking.", comment: ""))
                }

                Section {
                    Picker(NSLocalizedString("Injection Strategy", comment: ""), selection: $injectStrategy) {
                        ForEach(InjectorV3.Strategy.allCases, id: \.self) { strategy in
                            Text(strategy.localizedDescription).tag(strategy)
                        }
                    }
                } footer: {
                    paddedHeaderFooterText(NSLocalizedString("Choose how TrollFools tries possible targets. If the plug-in does not work as expected, try another option.", comment: ""))
                }

                Section {
                    Toggle(NSLocalizedString("Enable Compatibility Fallback", comment: ""), isOn: $useFrameworkEnumerationFallback)
                } footer: {
                    paddedHeaderFooterText(NSLocalizedString("If needed, TrollFools will use a compatibility mode to improve success rate. Keeping this on is recommended.", comment: ""))
                }

                Section {
                    Toggle(NSLocalizedString("Prefer Main Executable", comment: ""), isOn: $preferMainExecutable)
                } footer: {
                    paddedHeaderFooterText(NSLocalizedString("Try the app’s main file first. Turn this on when the plug-in does not seem active.", comment: ""))
                }

                Section {
                    Toggle(NSLocalizedString("Use Weak Reference", comment: ""), isOn: $useWeakReference)
                } footer: {
                    paddedHeaderFooterText(NSLocalizedString("Controls whether the app crashes when the plug-in cannot be found. Keeping this on can reduce unexpected crashes in some scenarios, but the plug-in will not work in those cases.", comment: ""))
                }

                Section {
                    Button {
                        InjectorV3.clearSmartHostPreferences(bid: app.bid)
                        smartChoicesCount = 0
                    } label: {
                        HStack {
                            Text(NSLocalizedString("Clear Remembered Smart Mode Choices", comment: ""))
                                .foregroundColor(smartChoicesCount > 0 ? .red : .secondary)
                            Spacer()
                            if smartChoicesCount > 0 {
                                Text("\(smartChoicesCount)")
                                    .font(.subheadline)
                                    .foregroundColor(.secondary)
                            }
                        }
                    }
                    .disabled(smartChoicesCount == 0)

                    Button {
                        resetToDefaults()
                    } label: {
                        Text(NSLocalizedString("Reset to Defaults", comment: ""))
                            .foregroundColor(isUsingDefaults ? .secondary : .red)
                    }
                    .disabled(isUsingDefaults)
                }
            }
            .navigationTitle(NSLocalizedString("Advanced Settings", comment: ""))
            .navigationBarTitleDisplayMode(.inline)
            .onAppear {
                app.loadIconIfNeeded()
                smartChoicesCount = InjectorV3.smartHostPreferences(bid: app.bid).count
            }
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button {
                        presentationMode.wrappedValue.dismiss()
                    } label: {
                        Text(NSLocalizedString("Done", comment: ""))
                    }
                }
            }
        }
        .navigationViewStyle(StackNavigationViewStyle())
    }

    private func resetToDefaults() {
        useWeakReference = true
        preferMainExecutable = false
        useFrameworkEnumerationFallback = true
        injectStrategy = .lexicographic
        useAdvancedInjection = false
        useSmartInjection = true
    }

    @ViewBuilder
    private func paddedHeaderFooterText(_ content: String) -> some View {
        if #available(iOS 15, *) {
            Text(content)
                .font(.footnote)
        } else {
            Text(content)
                .font(.footnote)
                .padding(.horizontal, 16)
        }
    }
}
