import Foundation
import Testing
@testable import MailCore

@Suite struct OAuthScopeTests {
    private let registry = OAuthClientRegistry(googleClientID: "123-abc.apps.googleusercontent.com", microsoftClientID: "client")

    @Test func microsoftSignInAsksForOpenIDWithEmail() throws {
        let client = try #require(registry.client(for: .microsoft))
        let url = client.authorizationRequest(loginHint: nil).url
        let scope = try #require(URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems?.first { $0.name == "scope" }?.value)
        let scopes = scope.split(separator: " ").map(String.init)
        #expect(scopes.contains("openid"))
        #expect(scopes.contains("email"))
        // Consent for push is asked up front, alongside mail.
        #expect(scopes.contains("https://graph.microsoft.com/Mail.ReadBasic"))
    }

    @Test func microsoftTokensAreForOneServiceOnly() throws {
        let client = try #require(registry.client(for: .microsoft))
        // Mail is read and sent through Graph, so the whole sign-in is one Graph token.
        #expect(client.tokenScopes == [
            "https://graph.microsoft.com/Mail.ReadWrite", "https://graph.microsoft.com/Mail.Send",
            "https://graph.microsoft.com/Mail.ReadBasic", "offline_access", "openid", "email", "profile",
        ])
    }

    @Test func aGraphOnlyClientKeepsItsScopes() throws {
        var client = try #require(registry.client(for: .microsoft))
        client.scopes = ["https://graph.microsoft.com/Mail.ReadBasic", "offline_access"]
        #expect(client.tokenScopes == client.scopes)
    }

    /// The calendar asks for shared calendars too (suggested meeting times). Connections made
    /// before don't have that: a refresh that's turned down tries again without it.
    @Test func calendarAccessAsksForSharedCalendarsAndOlderConnectionsStillRefresh() async throws {
        var client = try #require(registry.client(for: .microsoft, access: [.calendar]))
        #expect(client.scopes.contains("https://graph.microsoft.com/Calendars.Read.Shared"))
        #expect(client.laterScopes == ["https://graph.microsoft.com/Calendars.Read.Shared"])
        let asked = Asked()
        client.send = { request in
            let form = String(decoding: request.httpBody ?? Data(), as: UTF8.self).removingPercentEncoding ?? ""
            await asked.add(form)
            let shared = form.contains("Calendars.Read.Shared")
            let body = shared ? #"{"error":"invalid_grant","error_description":"consent required"}"# : #"{"access_token":"new","expires_in":3600}"#
            return (Data(body.utf8), HTTPURLResponse(url: request.url!, statusCode: shared ? 400 : 200, httpVersion: nil, headerFields: nil)!)
        }
        let tokens = try await client.refresh(OAuthTokens(accessToken: "old", refreshToken: "r", expiresAt: Date()))
        #expect(tokens.accessToken == "new")
        let forms = await asked.forms
        #expect(forms.count == 2)
        #expect(forms.last?.contains("Calendars.ReadWrite") == true)
    }

    // MARK: Mail and calendar in one sign-in

    private func scopes(of client: OAuthClient) throws -> [String] {
        let url = client.authorizationRequest(loginHint: nil).url
        let items = try #require(URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems)
        return try #require(items.first { $0.name == "scope" }?.value).split(separator: " ").map(String.init)
    }

    /// Signing in to Google with the calendar asks for both on one page, adding to what was
    /// granted before, so nobody signs in twice and signing in again doesn't drop the calendar.
    @Test func googleSignInCanAskForMailAndCalendarTogether() throws {
        let client = try #require(registry.client(for: .google, alsoAskingFor: [.calendar, .contacts]))
        let asked = try scopes(of: client)
        #expect(asked.contains("https://mail.google.com/"))
        #expect(asked.contains("https://www.googleapis.com/auth/calendar.events"))
        #expect(asked.contains("https://www.googleapis.com/auth/contacts.readonly"))
        #expect(Set(asked).count == asked.count)
        #expect(client.extraParameters["include_granted_scopes"] == "true")
    }

    @Test func withoutExtrasItIsTheMailSignIn() throws {
        let plain = try #require(registry.client(for: .google))
        let client = try #require(registry.client(for: .google, alsoAskingFor: []))
        #expect(client.scopes == plain.scopes)
        #expect(client.extraParameters == plain.extraParameters)
    }

    @Test func microsoftSignInAsksForTheCalendarOnTheSamePage() throws {
        let client = try #require(registry.client(for: .microsoft, alsoAskingFor: [.calendar]))
        #expect(client.scopes.contains("https://graph.microsoft.com/Mail.ReadWrite"))
        #expect(client.scopes.contains("https://graph.microsoft.com/Calendars.ReadWrite"))
        #expect(client.laterScopes == ["https://graph.microsoft.com/Calendars.Read.Shared"])
    }

    /// A shared mailbox opens with its owner's sign-in and asks for mail only.
    @Test func aSharedMailboxSignsInForMailOnly() throws {
        let shared = MailAccount(label: "Sales", address: EmailAddress(address: "sales@example.com"),
                                 connection: .graph(sharedMailbox: "sales@example.com"),
                                 auth: .oauth(provider: .microsoft, username: "me@example.com"))
        let client = try #require(registry.client(for: shared, alsoAskingFor: [.calendar]))
        #expect(!client.scopes.contains("https://graph.microsoft.com/Calendars.ReadWrite"))
    }

    /// People can untick the calendar on Google's page: only what was granted counts.
    @Test func onlyWhatWasGrantedCounts() {
        var tokens = OAuthTokens(accessToken: "a", refreshToken: "r", expiresAt: Date())
        #expect(tokens.covers([.calendar, .contacts], on: .google) == [.calendar, .contacts])
        tokens.grantedScopes = ["https://mail.google.com/", "https://www.googleapis.com/auth/contacts.readonly",
                                "https://www.googleapis.com/auth/contacts.other.readonly"]
        #expect(tokens.covers([.calendar, .contacts], on: .google) == [.contacts])
        // Microsoft may answer with short names, and personal accounts don't get shared
        // calendars or the work directory: the calendar and contacts still count.
        tokens.grantedScopes = ["Mail.ReadWrite", "Calendars.ReadWrite", "Contacts.Read", "offline_access"]
        #expect(tokens.covers([.calendar, .contacts], on: .microsoft) == [.calendar, .contacts])
    }

    @Test func theGrantedScopesAreKeptFromTheTokenAnswer() async throws {
        var client = try #require(registry.client(for: .google))
        client.send = { request in
            let body = #"{"access_token":"new","expires_in":3600,"scope":"https://mail.google.com/ email"}"#
            return (Data(body.utf8), HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!)
        }
        let tokens = try await client.refresh(OAuthTokens(accessToken: "old", refreshToken: "r", expiresAt: Date()))
        #expect(tokens.grantedScopes == ["https://mail.google.com/", "email"])
    }

    /// Accounts saved before what they use beside mail was kept still open.
    @Test func olderAccountsDecodeWithoutExtras() throws {
        var account = MailAccount(label: "Home", address: EmailAddress(address: "me@gmail.com"),
                                  connection: .sample, auth: .oauth(provider: .google, username: "me@gmail.com"))
        var object = try #require(try JSONSerialization.jsonObject(with: JSONEncoder().encode(account)) as? [String: Any])
        object["extras"] = nil
        let decoded = try JSONDecoder().decode(MailAccount.self, from: JSONSerialization.data(withJSONObject: object))
        #expect(decoded.extras == nil)
        account.extras = [.calendar]
        #expect(try JSONDecoder().decode(MailAccount.self, from: JSONEncoder().encode(account)).extras == [.calendar])
    }
}

private actor Asked {
    var forms: [String] = []
    func add(_ form: String) { forms.append(form) }
}
