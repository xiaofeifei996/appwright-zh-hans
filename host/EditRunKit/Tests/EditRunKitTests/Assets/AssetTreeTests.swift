import Testing
import Foundation
@testable import EditRunKit

@Suite struct AssetTreeTests {
    private func file(_ path: String, bytes: Int = 1) -> ProjectAsset {
        ProjectAsset(name: path, bytes: bytes, kind: AssetKind(fileName: path) ?? .text)
    }

    private func shape(_ nodes: [AssetNode]) -> [String] {
        nodes.flatMap { node -> [String] in
            switch node {
            case .folder(let path, let children): ["\(path)/"] + shape(children).map { "  " + $0 }
            case .file(let asset): [asset.name]
            }
        }
    }

    @Test func foldersFirstThenFiles() {
        let tree = AssetTree.build(files: [file("b.json"), file("Sounds/click.caf"), file("a.png")], folders: ["Sounds"])
        #expect(shape(tree) == ["Sounds/", "  Sounds/click.caf", "a.png", "b.json"])
    }

    @Test func emptyFolderAppears() {
        let tree = AssetTree.build(files: [file("a.png")], folders: ["Empty", "Empty/Inner"])
        #expect(shape(tree) == ["Empty/", "  Empty/Inner/", "a.png"])
    }

    @Test func aFolderImpliedByAFilePathAppearsEvenIfNotListed() {
        let tree = AssetTree.build(files: [file("x/y/z.txt")], folders: [])
        #expect(shape(tree) == ["x/", "  x/y/", "    x/y/z.txt"])
    }

    @Test func nestedOrdering() {
        let tree = AssetTree.build(
            files: [file("a/z.txt"), file("a/b/y.txt"), file("a/a.txt"), file("a/b/c/deep.txt"), file("top.txt")],
            folders: ["a", "a/b", "a/b/c"])
        #expect(shape(tree) == ["a/", "  a/b/", "    a/b/c/", "      a/b/c/deep.txt", "    a/b/y.txt", "  a/a.txt", "  a/z.txt", "top.txt"])
    }

    @Test func naturalNumberSort() {
        let tree = AssetTree.build(files: [file("frame10.png"), file("frame2.png"), file("frame1.png")], folders: ["Level 10", "Level 2"])
        #expect(shape(tree) == ["Level 2/", "Level 10/", "frame1.png", "frame2.png", "frame10.png"])
    }

    @Test func sortingIgnoresCase() {
        let tree = AssetTree.build(files: [file("b.png"), file("A.png")], folders: ["zeta", "Alpha"])
        #expect(shape(tree) == ["Alpha/", "zeta/", "A.png", "b.png"])
    }

    @Test func fileCountCountsEveryNestedFile() {
        let tree = AssetTree.build(files: [file("a/1.txt"), file("a/b/2.txt"), file("a/b/c/3.txt"), file("z.txt")], folders: ["a", "a/b", "a/b/c"])
        guard case .folder(_, let top) = tree[0] else { Issue.record("no folder"); return }
        #expect(tree[0].fileCount == 3)
        #expect(top[0].fileCount == 2)
        #expect(tree[1].fileCount == 1)
    }

    // MARK: Move destinations

    @Test func moveDestinationsExcludeTheItemItsDescendantsAndItsCurrentParent() {
        let files = [file("a/x.png"), file("b/y.png"), file("a/sub/z.png")]
        let folders = ["a", "a/sub", "b", "c"]
        #expect(AssetTree.moveDestinations(for: "a", files: files, folders: folders) == ["b", "c"])
        #expect(AssetTree.moveDestinations(for: "a/x.png", files: files, folders: folders) == ["a/sub", "b", "c"])
        #expect(AssetTree.moveDestinations(for: "b/y.png", files: files, folders: folders) == ["a", "a/sub", "c"])
    }

    @Test func moveDestinationsLeaveOutFoldersThatWouldPassFourLevels() {
        let files = [file("a/b/c.txt"), file("p/q/r/s.txt")]
        let folders = ["a", "a/b", "p", "p/q", "p/q/r"]
        // "a" spans 3 levels (a, a/b, c.txt), so it fits inside p (1 + 3) but not inside p/q (2 + 3 > 4).
        #expect(AssetTree.moveDestinations(for: "a", files: files, folders: folders) == ["p"])
        // A file fits in any folder up to 3 levels deep; its own folder is left out.
        #expect(AssetTree.moveDestinations(for: "a/b/c.txt", files: files, folders: folders) == ["a", "p", "p/q", "p/q/r"])
    }

    @Test func rootIsADestinationWhenTheItemIsNested() {
        #expect(AssetTree.canMoveToRoot("a/x.png"))
        #expect(!AssetTree.canMoveToRoot("x.png"))
    }
}
