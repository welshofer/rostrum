import Foundation
import Testing
@testable import LecternCore

@Suite struct StyleCatalogTests {
    private func tempDir() throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("lectern-style-catalog-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    @Test func skipsHiddenFilesAndHiddenDirectories() throws {
        let root = try tempDir()
        defer { try? FileManager.default.removeItem(at: root) }

        try "# Visible\n**Theme:** light\n".write(
            to: root.appendingPathComponent("visible.md"), atomically: true, encoding: .utf8
        )
        try "# Hidden File\n".write(
            to: root.appendingPathComponent(".secret.md"), atomically: true, encoding: .utf8
        )
        let hiddenDir = root.appendingPathComponent(".hidden-style", isDirectory: true)
        try FileManager.default.createDirectory(at: hiddenDir, withIntermediateDirectories: true)
        try "# Hidden Dir\n".write(
            to: hiddenDir.appendingPathComponent("design.md"), atomically: true, encoding: .utf8
        )

        let styles = try StyleCatalog().load(from: root)
        #expect(styles.map(\.slug) == ["visible"])
    }

    @Test func parsesCRLFBodyAndFrontmatterWhilePreservingBodyMetadata() throws {
        let root = try tempDir()
        defer { try? FileManager.default.removeItem(at: root) }

        let frontmatterCRLF = [
            "---",
            "name: \"Midnight Studio\"",
            "tags: [featured, dark]",
            "---",
            "# Ignored Heading",
            "**Category:** finance",
            "**Theme:** dark",
            "**Vibe:** Technical",
            "",
            "## Color palette",
            "- `#0b1020`",
            "- `#38bdf8`",
            "",
            "## Typography",
            "Families: 'IBM Plex Sans', sans-serif. Weights: 400, 600.",
            "",
        ].joined(separator: "\r\n")
        try frontmatterCRLF.write(
            to: root.appendingPathComponent("midnight.md"), atomically: true, encoding: .utf8
        )

        let plainCRLF = [
            "# Warm Paper",
            "**Category:** editorial",
            "**Theme:** light",
            "**Vibe:** Editorial",
            "",
            "## Color palette",
            "- `#faf8f5`",
            "- `#1c1917`",
            "",
            "## Typography",
            "Families: \"Georgia\", serif. Weights: 400.",
            "",
        ].joined(separator: "\r\n")
        try plainCRLF.write(
            to: root.appendingPathComponent("warm.md"), atomically: true, encoding: .utf8
        )

        let styles = try StyleCatalog().load(from: root)
        let midnight = try #require(styles.first { $0.slug == "midnight" })
        #expect(midnight.name == "Midnight Studio")
        #expect(midnight.tags == ["featured", "dark"])
        #expect(midnight.category == "finance")
        #expect(midnight.vibe == "Technical")
        #expect(midnight.theme == .dark)
        #expect(midnight.badge == "Technical · Dark")
        #expect(midnight.swatches == ["#0b1020", "#38bdf8"])
        #expect(midnight.displayFont == "IBM Plex Sans")

        let warm = try #require(styles.first { $0.slug == "warm" })
        #expect(warm.name == "Warm Paper")
        #expect(warm.category == "editorial")
        #expect(warm.vibe == "Editorial")
        #expect(warm.theme == .light)
        #expect(warm.swatches == ["#faf8f5", "#1c1917"])
        #expect(warm.displayFont == "Georgia")
        #expect(warm.tags == ["editorial", "editorial", "light"] || (warm.tags.contains("editorial") && warm.tags.contains("light")))
    }

    @Test func unclosedHorizontalRuleIsNotTreatedAsFrontmatter() throws {
        let root = try tempDir()
        defer { try? FileManager.default.removeItem(at: root) }

        let unclosedRule = """
        ---
        # Swiss Grid

        **Category:** enterprise
        **Theme:** light
        **Vibe:** Corporate

        ## Color palette
        - `#ffffff`
        - `#e11d48`

        ## Typography
        Families: "Helvetica Neue", sans-serif. Weights: 400, 700.
        """
        try unclosedRule.write(
            to: root.appendingPathComponent("swiss.md"), atomically: true, encoding: .utf8
        )

        let fourDashes = """
        ----
        # Four Dashes
        **Theme:** dark
        """
        try fourDashes.write(
            to: root.appendingPathComponent("dashes.md"), atomically: true, encoding: .utf8
        )

        let styles = try StyleCatalog().load(from: root)
        let swiss = try #require(styles.first { $0.slug == "swiss" })
        #expect(swiss.name == "Swiss Grid")
        #expect(swiss.category == "enterprise")
        #expect(swiss.vibe == "Corporate")
        #expect(swiss.theme == .light)
        #expect(swiss.swatches == ["#ffffff", "#e11d48"])
        #expect(swiss.displayFont == "Helvetica Neue")

        let dashes = try #require(styles.first { $0.slug == "dashes" })
        #expect(dashes.name == "Four Dashes")
        #expect(dashes.theme == .dark)
    }

    @Test func partialFrontmatterFallsBackToBodyHeadingAndTags() throws {
        let root = try tempDir()
        defer { try? FileManager.default.removeItem(at: root) }

        let nameOnly = """
        ---
        name: "Custom Slate"
        ---
        **Category:** finance
        **Theme:** dark
        **Vibe:** Corporate
        """
        try nameOnly.write(to: root.appendingPathComponent("slate.md"), atomically: true, encoding: .utf8)

        let tagsOnly = """
        ---
        tags: [custom]
        ---
        # Heading Fallback
        **Theme:** light
        """
        try tagsOnly.write(to: root.appendingPathComponent("heading.md"), atomically: true, encoding: .utf8)

        let styles = try StyleCatalog().load(from: root)
        let slate = try #require(styles.first { $0.slug == "slate" })
        #expect(slate.name == "Custom Slate")
        #expect(slate.tags == ["finance", "corporate", "dark"])

        let heading = try #require(styles.first { $0.slug == "heading" })
        #expect(heading.name == "Heading Fallback")
        #expect(heading.tags == ["custom"])
        #expect(heading.theme == .light)
    }
}
