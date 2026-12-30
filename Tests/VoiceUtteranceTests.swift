import Foundation

@main enum VoiceUtteranceTests {
    static func main() {
        func update(_ text: String, _ a: Double, _ b: Double, final: Bool = false) -> VoiceUpdate {
            VoiceUpdate(fragments:[VoiceFragment(text:text,final:final,begin:a,end:b)],cumulative:false)
        }
        var buffer = VoiceUtterance()
        var endpoint = VoiceEndpoint()
        _ = buffer.accept(update("豆",0,0.4))
        endpoint.revision(at:0.4)
        endpoint.speech(at:0.6)
        precondition(!endpoint.ready(at:1.2))
        _ = buffer.accept(update("豆豆",0,0.65,final:true))
        endpoint.revision(at:0.8)
        endpoint.speech(at:1.3)
        precondition(!endpoint.ready(at:2.0))
        _ = buffer.accept(update("过",1.1,1.5))
        _ = buffer.accept(update("过来",1.1,1.75,final:true))
        endpoint.revision(at:1.8)
        precondition(!endpoint.ready(at:2.3))
        precondition(endpoint.ready(at:2.86))
        let phrase = buffer.commit()!
        precondition(LocalPetCommandParser.parse(phrase,name:"豆豆") == .come)
        precondition(buffer.commit() == nil)
        precondition(!buffer.accept(update("过来",1.1,1.75,final:true)))
        _ = buffer.accept(update("坐下",3,3.6,final:true))
        precondition(LocalPetCommandParser.parse(buffer.commit()!,name:"豆豆") == .sit)

        var revision = VoiceUtterance()
        _ = revision.accept(update("豆豆过来",0,2))
        _ = revision.accept(update("豆豆，",0,0.8,final:true))
        precondition(LocalPetCommandParser.parse(revision.text,name:"豆豆") == .come)
        _ = revision.accept(update("过来",0.8,2,final:true))
        precondition(LocalPetCommandParser.parse(revision.commit()!,name:"豆豆") == .come)

        var legacy = VoiceUtterance()
        let first = VoiceFragment(text:"sit down",final:false,begin:0,end:1)
        _ = legacy.accept(VoiceUpdate(fragments:[first],cumulative:true))
        precondition(LocalPetCommandParser.parse(legacy.commit()!,name:"Buddy") == .sit)
        let revised = VoiceFragment(text:"sit, down",final:false,begin:0,end:1.01)
        let fresh = VoiceFragment(text:"come here",final:false,begin:2,end:3)
        _ = legacy.accept(VoiceUpdate(fragments:[revised,fresh],cumulative:true))
        precondition(LocalPetCommandParser.parse(legacy.commit()!,name:"Buddy") == .come)
        endpoint.reset()
        precondition(!endpoint.ready(at:99))
        print("PASS: silence endpoint, partial revisions, final precedence, name+command once, late duplicate, legacy snapshot")
    }
}
