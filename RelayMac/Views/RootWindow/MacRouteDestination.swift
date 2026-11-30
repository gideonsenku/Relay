//
//  MacRouteDestination.swift
//  RelayMac
//

import SwiftUI

/// Resolves a pushed `MacRoute` against the live catalog, so a page follows
/// BoxJS changes while it is open.
struct MacRouteDestination: View {
    @EnvironmentObject var catalog: AppCatalog
    let route: MacRoute

    var body: some View {
        switch route {
        case .app(let id):
            if let app = catalog.appsByID[id] {
                MacAppDetailView(app: app)
                    .id(id)
            } else {
                ContentUnavailableView(
                    "应用不存在",
                    systemImage: "exclamationmark.triangle",
                    description: Text("BoxJS 里已经没有 id 为 \(id) 的应用。")
                )
            }
        case .subscription(let url):
            AppsListView(scope: .subscription(url))
        case .backup(let id):
            MacBackupDetailView(bakId: id)
        case .run(let id):
            RunDetailView(recordID: id)
        }
    }
}
