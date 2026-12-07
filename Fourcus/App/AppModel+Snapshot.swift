import Foundation

extension AppModel {
    /** Writes the snapshot folder and commits it to git when that is switched on. */
    func saveSnapshot() {
        let settings = workspace.settings
        let directory = SnapshotService.directory(for: settings)
        let commit = settings.snapshotCommitsToGit
        let data: PortableData
        do {
            data = try store.portableData()
        } catch {
            report(error)
            return
        }
        show("Saving snapshot")
        Task.detached {
            let outcome = Result { try SnapshotService.save(data, to: directory, commit: commit, now: Date()) }
            await MainActor.run { self.finishSnapshot(outcome) }
        }
    }

    private func finishSnapshot(_ outcome: Result<SnapshotResult, Error>) {
        switch outcome {
        case .success(let result):
            if let gitError = result.gitError {
                show("Snapshot saved. git failed: \(gitError)")
            } else if result.committed {
                show("Snapshot saved and committed to \(result.directory.path)")
            } else if workspace.settings.snapshotCommitsToGit {
                show("Snapshot saved. Nothing changed since the last commit")
            } else {
                show("Snapshot saved to \(result.directory.path)")
            }
        case .failure(let error):
            report(error)
        }
    }

    /** Replaces tasks, projects, and organizations with the snapshot folder's contents. */
    func restoreSnapshot() {
        let directory = SnapshotService.directory(for: workspace.settings)
        attempt {
            let data = try SnapshotService.load(from: directory)
            try store.restore(data)
            show("Restored \(data.tasks.count) tasks from \(directory.path)")
        }
    }
}
