import SwiftUI
import WidgetKit

@main
struct AltWidgetBundle: WidgetBundle {
    var body: some Widget { VioletStatusWidget() }
}

private struct VioletEntry: TimelineEntry {
    let date: Date
    let expiry: Date?
    let recent: String?
}

private struct VioletProvider: TimelineProvider {
    func placeholder(in context: Context) -> VioletEntry {
        VioletEntry(date: Date(), expiry: nil, recent: nil)
    }
    func getSnapshot(in context: Context, completion: @escaping (VioletEntry) -> Void) { completion(current()) }
    func getTimeline(in context: Context, completion: @escaping (Timeline<VioletEntry>) -> Void) {
        completion(Timeline(entries: [current()], policy: .after(Date().addingTimeInterval(3600))))
    }
    private func current() -> VioletEntry {
        let defaults = Bundle.main.altstoreAppGroup.flatMap { UserDefaults(suiteName: $0) }
        return VioletEntry(date: Date(), expiry: defaults?.object(forKey: "violet.expiry") as? Date,
                           recent: defaults?.string(forKey: "violet.recent"))
    }
}

private struct VioletStatusWidget: Widget {
    var body: some WidgetConfiguration {
        StaticConfiguration(kind: "VioletStatus", provider: VioletProvider()) { entry in
            if #available(iOSApplicationExtension 17, *) {
                VioletWidgetContent(entry: entry).containerBackground(for: .widget) { Color(red: 0.443, green: 0.169, blue: 0.953) }
            } else {
                VioletWidgetContent(entry: entry).padding().background(Color(red: 0.443, green: 0.169, blue: 0.953))
            }
        }
        .supportedFamilies([.systemSmall, .systemMedium])
        .configurationDisplayName("Violet")
        .description("Check certificate expiry and open your IPA library.")
    }
}

private struct VioletWidgetContent: View {
    let entry: VioletEntry
    var body: some View {
        VStack(alignment: .leading, spacing: 7) {
            Label("Violet", systemImage: "signature").font(.headline)
            if let date = entry.expiry {
                Text(date <= entry.date ? "Expired" : "Certificate expires").font(.caption)
                Text(date, style: .date).font(.subheadline.bold())
            } else { Text("Open library") }
            if let name = entry.recent { Text("Last signed · " + name).font(.caption).lineLimit(1).privacySensitive() }
        }.foregroundColor(.white).frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
            .widgetURL(URL(string: "violet://library"))
    }
}
