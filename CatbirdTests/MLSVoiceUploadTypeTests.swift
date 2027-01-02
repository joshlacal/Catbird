import Testing

@testable import Catbird

@Suite("MLS voice upload media type")
struct MLSVoiceUploadTypeTests {
  @Test("Voice uploads name a media type that a PDS stores unchanged")
  func uploadMediaTypeHasNoParameters() {
    #expect(MLSVoiceSender.uploadMimeType == "audio/ogg")
  }
}
