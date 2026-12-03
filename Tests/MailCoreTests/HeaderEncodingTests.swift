import Foundation
import Testing
@testable import MailCore

/// Headers written the way strict servers (iCloud's [HM108]) accept: encoded words of at most
/// 75 characters, lines folded under 78, no stray space for a blank name, and no encoded word
/// inside quotes. Names stay readable wherever people see them.
@Suite struct HeaderEncodingTests {
    private func headers(_ draft: Draft) -> [String] {
        let text = String(decoding: MessageBuilder.build(draft), as: UTF8.self)
        let head = text.components(separatedBy: "\r\n\r\n").first ?? ""
        return head.components(separatedBy: "\r\n")
    }

    private func encodedWords(in line: String) -> [String] {
        let regex = try! NSRegularExpression(pattern: #"=\?[^?]+\?[BbQq]\?[^?]*\?="#)
        let ns = line as NSString
        return regex.matches(in: line, range: NSRange(location: 0, length: ns.length)).map { ns.substring(with: $0.range) }
    }

    @Test func longSubjectsWithCurlyQuotesAreSplitAndFolded() {
        let subject = "Re: \u{201C}Offerte\u{201D} voor het caf\u{E9} \u{2013} definitieve versie met alle wijzigingen van vandaag"
        let draft = Draft(from: EmailAddress(address: "me@icloud.com"), to: [EmailAddress(address: "sam@example.com")], subject: subject, text: "Hi")
        let lines = headers(draft)
        for line in lines { #expect(line.count <= 76, "\(line)") }
        let subjectStart = lines.firstIndex { $0.hasPrefix("Subject: ") }!
        var unfolded = lines[subjectStart]
        for line in lines[(subjectStart + 1)...] where line.hasPrefix(" ") { unfolded += line }
        for word in encodedWords(in: unfolded) { #expect(word.count <= 75) }
        #expect(MIMEWords.decode(String(unfolded.dropFirst("Subject: ".count))) == subject)
    }

    @Test func splittingNeverBreaksACharacter() {
        let text = String(repeating: "Zo\u{EB} \u{1F44B}\u{1F3FD} ", count: 20)
        #expect(MIMEWords.decode(MIMEWords.encodeWords(text)) == text)
        for word in MIMEWords.encodeWords(text).split(separator: " ") { #expect(word.count <= 75) }
    }

    @Test func plainTextStaysAsItIs() {
        #expect(MIMEWords.encodeWords("Quarter plan") == "Quarter plan")
    }

    @Test func aBlankNameLeavesJustTheAddress() throws {
        let saved = try JSONDecoder().decode(EmailAddress.self, from: Data(#"{"name":"  ","address":"sam@example.com"}"#.utf8))
        #expect(saved.encodedHeaderValue == "sam@example.com")
        #expect(saved.headerValue == "sam@example.com")
        let draft = Draft(from: EmailAddress(address: "me@icloud.com"), to: [saved], subject: "Hi", text: "Hi")
        #expect(headers(draft).contains("To: sam@example.com"))
    }

    @Test func namesWithAccentsAreEncodedWithoutQuotes() {
        let address = EmailAddress(name: "M\u{FC}ller, J\u{FC}rgen", address: "j@example.com")
        let written = address.encodedHeaderValue
        #expect(!written.contains("\""))
        #expect(written.hasSuffix(" <j@example.com>"))
        #expect(MIMEWords.decode(String(written.dropLast(" <j@example.com>".count))) == "M\u{FC}ller, J\u{FC}rgen")
        // People see the name itself.
        #expect(address.headerValue == "\"M\u{FC}ller, J\u{FC}rgen\" <j@example.com>")
    }

    @Test func plainNamesWithADotAreQuotedInTheMessageOnly() {
        let address = EmailAddress(name: "Kaan M.", address: "k@example.com")
        #expect(address.encodedHeaderValue == "\"Kaan M.\" <k@example.com>")
        #expect(address.headerValue == "Kaan M. <k@example.com>")
    }

    @Test func manyRecipientsAreFoldedBetweenAddresses() {
        let people = (0..<12).map { EmailAddress(name: "Person \($0)", address: "person\($0)@example.com") }
        let draft = Draft(from: EmailAddress(address: "me@icloud.com"), to: people, subject: "Team", text: "Hi")
        let lines = headers(draft)
        for line in lines { #expect(line.count <= 78) }
        let toStart = lines.firstIndex { $0.hasPrefix("To: ") }!
        var unfolded = lines[toStart]
        for line in lines[(toStart + 1)...] where line.hasPrefix(" ") { unfolded += line }
        #expect(EmailAddress.parseList(String(unfolded.dropFirst(4)))?.count == 12)
    }
}
