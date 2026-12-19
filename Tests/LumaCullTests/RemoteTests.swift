import Foundation
import Testing
@testable import LumaCull

@Suite("External model response")
struct RemoteTests {
    @Test("Block cleartext remote networks, permit local model servers, validate score and JSON")
    func parse() throws {
        #expect(throws:RemoteError.self) { try RemoteScorer(endpoint:"http://invalid.test/a",key:"",model:"test") }
        let service = try RemoteScorer(endpoint:"http://127.0.0.1:8080/v1/chat/completions",key:"",model:"test")
        func response(_ score:Int) throws -> Data {
            let content = "返回 {\"score\":\(score),\"reason\":\"细节清晰\"}"
            return try JSONSerialization.data(withJSONObject:["choices":[["message":["content":content]]]])
        }
        #expect(try service.parse(response(89)).score == 89)
        #expect(throws:RemoteError.self) { try service.parse(response(110)) }
        #expect(throws:RemoteError.self) { try service.parse(Data()) }
    }
}
