import Foundation

// MARK: - Download completion / failure announce
// Completion announces then runs
// `handleDownloadCompleted`; failure only announces. Pure install so tests
// can assert the callbacks land without standing up the whole root.

@MainActor
enum FinletTVDownloadHooks {
    static func install(downloads: DownloadManager, store: AppStore) {
        downloads.onItemCompleted = { record in
            Task { @MainActor in
                Announce.post(
                    AppCopy(mode: store.uiMode).downloadFinished(name: record.item.name)
                )
                await store.handleDownloadCompleted(record)
            }
        }
        downloads.onItemFailed = { record in
            Task { @MainActor in
                Announce.post(
                    AppCopy(mode: store.uiMode).downloadFailed(name: record.item.name)
                )
            }
        }
    }
}
