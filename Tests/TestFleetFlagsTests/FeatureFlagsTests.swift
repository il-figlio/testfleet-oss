import Foundation
import TestFleetFlags
import Testing

@Test func buildSpecificFlagsHaveSafeDefaults() throws {
    let build = try #require(TestFleetFlags.Build(bundle:"io.example.beta",version:"1.0",number:"4"))
    let url = try #require(URL(string:"https://example.org"))
    #expect(build.endpoint(on:url)?.absoluteString == "https://example.org/features/io.example.beta/IOS/1.0/4.json")
    #expect(build.endpoint(on:URL(string:"http://example.org")!) == nil)
    let data = Data(#"{"schema":1,"revision":3,"bundle":"io.example.beta","number":"4","version":"1.0","platform":"IOS","flags":{"lights":true,"fog":false}}"#.utf8)
    let flags = try #require(TestFleetFlags(data:data,for:build))
    #expect(flags.enabled("lights"))
    #expect(!flags.enabled("fog",default:true))
    #expect(!flags.enabled("neverSent"))
    #expect(TestFleetFlags().enabled("stable",default:true))
    #expect(TestFleetFlags(data:data,for:build,minimumRevision:4) == nil)
    #expect(TestFleetFlags(data:data,for:.init(bundle:"io.example.beta",version:"1.1",number:"4")!) == nil)
    #expect(TestFleetFlags(data:data,for:.init(bundle:"io.example.beta",version:"1.0",number:"5")!) == nil)
    #expect(TestFleetFlags(data:data,for:.init(bundle:"io.example.other",version:"1.0",number:"4")!) == nil)
    #expect(TestFleetFlags(data:Data(repeating:10,count:32_769),for:build) == nil)
    #expect(TestFleetFlags.Build(bundle:"../invalid",version:"1.0",number:"4") == nil)
}
