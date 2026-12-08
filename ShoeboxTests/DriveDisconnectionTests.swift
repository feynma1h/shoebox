import Foundation
import Testing
@testable import Shoebox

@MainActor
struct DriveDisconnectionTests {
    let drive = UUID()
    let other = UUID()

    @Test func leavingADriveGoesBackToTheLibraryAndOffersTheWayBack() {
        let state = AppState()
        state.selection = .source(drive)
        state.path = [FolderRef(sourceID: drive, path: "2023"), FolderRef(sourceID: drive, path: "2023/Trip")]

        state.driveDisconnected(drive, name: "Card")
        #expect(state.selection == .library)
        #expect(state.driveNotice?.kind == .disconnected)

        state.driveReconnected(drive, name: "Card")
        #expect(state.driveNotice?.kind == .reconnected)

        state.returnToPlace(on: drive)
        #expect(state.selection == .source(drive))
        // The selection change handler applies the pending path.
        #expect(state.takePendingPath().map(\.path) == ["2023", "2023/Trip"])
        #expect(state.driveNotice == nil)
    }

    @Test func otherDrivesPagesAreLeftAlone() {
        let state = AppState()
        state.selection = .source(other)
        state.path = [FolderRef(sourceID: other, path: "A")]

        state.driveDisconnected(drive, name: "Card")
        #expect(state.selection == .source(other))
        #expect(state.path.map(\.path) == ["A"])
        #expect(state.driveNotice == nil)

        // Coming back without having been taken off it: nothing to offer.
        state.driveReconnected(drive, name: "Card")
        #expect(state.driveNotice == nil)
    }

    @Test func onlyTheDisconnectedDrivesFoldersArePopped() {
        let state = AppState()
        state.selection = .library
        state.path = [FolderRef(sourceID: other, path: "A"), FolderRef(sourceID: drive, path: "B")]

        state.driveDisconnected(drive, name: "Card")
        #expect(state.selection == .library)
        #expect(state.path.map(\.path) == ["A"])

        state.returnToPlace(on: drive)
        #expect(state.path.map(\.path) == ["A", "B"])
    }

    @Test func removingTheDriveForgetsThePlace() {
        let state = AppState()
        state.selection = .folder(sourceID: drive, path: "X")
        state.driveDisconnected(drive, name: "Card")
        state.forgetPlace(on: drive)
        state.driveReconnected(drive, name: "Card")
        #expect(state.driveNotice == nil)
        #expect(state.selection == .library)
    }
}
