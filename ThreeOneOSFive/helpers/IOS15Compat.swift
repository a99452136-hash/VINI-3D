import SwiftUI
import UIKit

/// iOS 15 compatibility shims. Keep usage minimal and remove when min target >= 16.

struct CompatNavigationStack<Content: View>: View {
    @ViewBuilder let content: () -> Content

    var body: some View {
        if #available(iOS 16.0, *) {
            NavigationStack(root: content)
        } else {
            NavigationView(content: content)
                .navigationViewStyle(.stack)
        }
    }
}

struct CompatLabeledContent<Content: View>: View {
    let label: String
    @ViewBuilder let content: () -> Content

    init(_ label: String, @ViewBuilder content: @escaping () -> Content) {
        self.label = label
        self.content = content
    }

    var body: some View {
        HStack {
            Text(label)
            Spacer()
            content()
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.trailing)
        }
    }
}

extension CompatLabeledContent where Content == Text {
    init(_ label: String, value: String) {
        self.label = label
        self.content = { Text(value) }
    }
}

struct CompatShareLink<Label: View>: View {
    let items: [Any]
    @ViewBuilder let label: () -> Label
    @State private var isPresented = false

    init(item: URL, @ViewBuilder label: @escaping () -> Label) {
        self.items = [item]
        self.label = label
    }

    init(item: String, @ViewBuilder label: @escaping () -> Label) {
        self.items = [item]
        self.label = label
    }

    var body: some View {
        if #available(iOS 16.0, *) {
            if let url = items.first as? URL {
                ShareLink(item: url, label: label)
            } else if let text = items.first as? String {
                ShareLink(item: text, label: label)
            } else {
                Button(action: { isPresented = true }, label: label)
            }
        } else {
            Button(action: { isPresented = true }, label: label)
                .sheet(isPresented: $isPresented) {
                    ActivityViewController(activityItems: items)
                }
        }
    }
}

private struct ActivityViewController: UIViewControllerRepresentable {
    let activityItems: [Any]

    func makeUIViewController(context: Context) -> UIActivityViewController {
        UIActivityViewController(activityItems: activityItems, applicationActivities: nil)
    }

    func updateUIViewController(_ uiViewController: UIActivityViewController, context: Context) {}
}

extension View {
    @ViewBuilder
    func compatScrollContentBackgroundHidden() -> some View {
        if #available(iOS 16.0, *) {
            self.scrollContentBackground(.hidden)
        } else {
            self
        }
    }

    @ViewBuilder
    func compatFontWeight(_ weight: Font.Weight) -> some View {
        if #available(iOS 16.0, *) {
            self.fontWeight(weight)
        } else {
            self
        }
    }
}
