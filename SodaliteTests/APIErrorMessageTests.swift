import Testing
import Foundation
@testable import Sodalite

/// An error body becomes on-screen text only when it reads as a sentence (Sodalite#261).
struct APIErrorMessageTests {

    @Test func jsonMessageIsTheReason() {
        #expect(APIError.extractErrorMessage(from: Data(#"{"message":"Invalid user"}"#.utf8)) == "Invalid user")
        #expect(APIError.extractErrorMessage(from: Data(#"{"error":"Bad PIN"}"#.utf8)) == "Bad PIN")
    }

    @Test func plainTextBodyIsTheReason() {
        #expect(APIError.extractErrorMessage(from: Data("  Error processing request.\n".utf8)) == "Error processing request.")
    }

    @Test func htmlPageIsNoReason() {
        // What demo.jellyfin.org/stable sends for a wrong password, as reported.
        let page = #"""

        <html> <head> <link href="https://fonts.googleapis.com/css2?family=Inter" rel="stylesheet"></head>
        <body><h1>401</h1></body></html>
        """#
        #expect(APIError.extractErrorMessage(from: Data(page.utf8)) == nil)
        #expect(APIError.extractErrorMessage(from: Data("<!DOCTYPE html><html></html>".utf8)) == nil)
        #expect(APIError.extractErrorMessage(from: Data(#"<?xml version="1.0"?><error/>"#.utf8)) == nil)
    }

    @Test func unauthorizedWithAnHTMLPageShowsTheDefaultText() {
        let error = APIError.unauthorized(message: APIError.extractErrorMessage(from: Data("<html><body>401</body></html>".utf8)))
        #expect(error.errorDescription == String(localized: "error.unauthorized", defaultValue: "Authentication required"))
    }

    @Test func httpErrorWithAnHTMLPageShowsTheCodeOnly() {
        let error = APIError.httpError(statusCode: 502, data: Data("<html><title>502 Bad Gateway</title></html>".utf8))
        let text = error.errorDescription ?? ""
        #expect(text.contains("502"))
        #expect(!text.contains("<"))
    }
}
