import XCTest
@testable import DCLixKit

/// The `.HLP` library DCLixKit contributes, and the merge that folds it
/// into a host's existing library without duplicating a topic.
@MainActor
final class HelpLibraryTests: XCTestCase {

    /// A stand-in for a host's own library: the same `.HLP` shape, with
    /// the three level-1 keys that genuinely collide.
    private let hostSource = """
    1 @
      Executes a command procedure.

    1 ACCOUNTING
      Displays a per-user summary of the resources consumed on this node.

      Format:

        ACCOUNTING

    1 COPY
      Creates a new file from one or more existing files.

    2 /LOG
      Controls whether the command displays each file copied.

    1 SET
      Sets or changes a characteristic of the current process.

    1 SHOW
      Displays information about the system.

    1 APPCP
      The VAL control program.
    """

    private var merged: String { DCLixHelp.source(mergedWith: hostSource) }

    /// Every level-1 key in a `.HLP` source, in order.
    private func topics(_ source: String) -> [String] {
        source.components(separatedBy: "\n")
            .filter { $0.hasPrefix("1 ") }
            .map { String($0.dropFirst(2)).trimmingCharacters(in: .whitespaces).uppercased() }
    }

    /// The level-2 subtopics under a level-1 key.
    private func subtopics(of topic: String, in source: String) -> [String] {
        var inTopic = false
        var found: [String] = []
        for line in source.components(separatedBy: "\n") {
            if line.hasPrefix("1 ") {
                inTopic = String(line.dropFirst(2))
                    .trimmingCharacters(in: .whitespaces).uppercased() == topic
                continue
            }
            if inTopic, line.hasPrefix("2 ") {
                found.append(String(line.dropFirst(2)).trimmingCharacters(in: .whitespaces))
            }
        }
        return found
    }

    // MARK: -- coverage

    func testEveryAddedVerbHasATopic() {
        let keys = Set(topics(DCLixHelp.source))
        for verb in DCLix.addedVerbs {
            XCTAssertTrue(keys.contains(verb), "HELP \(verb) is missing")
        }
        XCTAssertTrue(keys.contains("LANGUAGES"), "the language overview topic")
    }

    func testEveryLanguageTopicNamesItsFileType() {
        for entry in LanguageCatalog.entries {
            guard let range = DCLixHelp.source.range(of: "\n1 \(entry.verb)\n") else {
                return XCTFail("no topic for \(entry.verb)")
            }
            let body = DCLixHelp.source[range.upperBound...]
                .prefix(while: { _ in true })
                .components(separatedBy: "\n1 ").first ?? ""
            XCTAssertTrue(body.contains(".\(entry.fileType)"),
                          "\(entry.verb) must document its .\(entry.fileType) default type")
            XCTAssertTrue(body.contains("Format:"),
                          "\(entry.verb) must have a Format: section, as VMS help does")
        }
    }

    /// The library is written in the DEC/VSI documentation voice, which
    /// a host library follows: a gloss, then Format:.
    func testTopicsFollowTheVMSHouseStyle() {
        for topic in ["FORTRAN", "AUTHORIZE", "SYSMAN", "SYSMGR", "CLUSTERUI", "MCR"] {
            guard let range = DCLixHelp.source.range(of: "\n1 \(topic)\n") else {
                return XCTFail("no topic for \(topic)")
            }
            let body = String(DCLixHelp.source[range.upperBound...])
                .components(separatedBy: "\n1 ").first ?? ""
            XCTAssertTrue(body.contains("Format:"), "\(topic) needs a Format: section")
            XCTAssertFalse(body.hasPrefix("\n"), "\(topic) should open with its gloss")
        }
    }

    /// Lines must fit a VT terminal; a host library wraps at the same
    /// width.
    func testNoLineIsTooWideForATerminal() {
        for (number, line) in DCLixHelp.source
            .components(separatedBy: "\n").enumerated() {
            XCTAssertLessThanOrEqual(line.count, 78,
                                     "line \(number + 1) is \(line.count) columns: \(line)")
        }
    }

    // MARK: -- the merge

    func testCollidingTopicsAreMergedNotDuplicated() {
        let keys = topics(merged)
        for colliding in ["SET", "SHOW", "ACCOUNTING"] {
            XCTAssertEqual(keys.filter { $0 == colliding }.count, 1,
                           "\(colliding) must appear once, not twice")
        }
    }

    func testTheHostsOwnTextSurvivesTheMerge() {
        XCTAssertTrue(merged.contains("Sets or changes a characteristic of the current process."),
                      "the host's SET gloss is authoritative")
        XCTAssertTrue(merged.contains("Displays information about the system."),
                      "the host's SHOW gloss is authoritative")
        XCTAssertTrue(merged.contains("The VAL control program."))
        XCTAssertTrue(merged.contains("Creates a new file from one or more existing files."))
        // And its own subtopics.
        XCTAssertTrue(subtopics(of: "COPY", in: merged).contains("/LOG"))
    }

    func testNewSubtopicsAreAddedToTheHostsTopic() {
        let showSubtopics = subtopics(of: "SHOW", in: merged)
        for added in ["QUEUE", "ENTRY", "SECURITY", "IDENTIFIER", "PRIVILEGES", "ACCOUNTING"] {
            XCTAssertTrue(showSubtopics.contains(added), "HELP SHOW \(added) is missing")
        }
        let setSubtopics = subtopics(of: "SET", in: merged)
        for added in ["SECURITY", "ACL", "QUEUE", "ENTRY"] {
            XCTAssertTrue(setSubtopics.contains(added), "HELP SET \(added) is missing")
        }
        XCTAssertTrue(subtopics(of: "ACCOUNTING", in: merged).contains("Journal"))
    }

    func testNewTopicsAreAppended() {
        let keys = Set(topics(merged))
        for added in ["FORTRAN", "SYSMAN", "AUTHORIZE", "UAF", "SYSMGR",
                      "CLUSTERUI", "MCR", "LANGUAGES"] {
            XCTAssertTrue(keys.contains(added), "\(added) must be added as a new topic")
        }
    }

    func testTheHostsTopicOrderIsPreserved() {
        let hostKeys = topics(hostSource)
        let mergedKeys = topics(merged)
        XCTAssertEqual(Array(mergedKeys.prefix(hostKeys.count)), hostKeys,
                       "the host's topics keep their order; ours follow")
    }

    /// Merging twice must not double anything -- a host that rebuilds its
    /// help cache should get the same library each time.
    func testMergeIsIdempotentPerParse() {
        let once = DCLixHelp.source(mergedWith: hostSource)
        let onceAgain = DCLixHelp.source(mergedWith: hostSource)
        XCTAssertEqual(once, onceAgain)
    }

    /// A host with no library of its own gets the fragment unchanged.
    func testMergingIntoAnEmptyLibrary() {
        let alone = DCLixHelp.source(mergedWith: "")
        XCTAssertTrue(topics(alone).contains("FORTRAN"))
        XCTAssertTrue(topics(alone).contains("SHOW"))
    }

    /// The substitution tokens the host's parser resolves must be spelled
    /// the way it expects, or they would print literally.
    func testSubstitutionTokensAreWellFormed() {
        for token in ["$OSTITLE$", "$NODE$"] {
            XCTAssertTrue(DCLixHelp.source.contains(token),
                          "\(token) should be used at least once")
        }
        // No half-written token.
        let stray = DCLixHelp.source.components(separatedBy: "$").count - 1
        XCTAssertEqual(stray % 2, 0, "unbalanced $ -- a substitution token is malformed")
    }
}
