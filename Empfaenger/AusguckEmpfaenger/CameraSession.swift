import AusguckKit
import Foundation
import Observation

/// Everything that belongs to one paired camera (one Mac): its connection,
/// video renderer and audio player. A second camera would be a second session.
@MainActor
@Observable
final class CameraSession {
    let pairing: Pairing
    let connection: ReceiverConnection
    @ObservationIgnored let video = VideoRenderer()
    let audio = AudioPlayer()

    init(pairing: Pairing) {
        self.pairing = pairing
        connection = ReceiverConnection(pairing: pairing)

        let connection = connection
        let video = video
        let audio = audio

        video.onNeedKeyframe = { connection.send(.requestKeyframe) }
        connection.onHello = { hello in
            audio.start(sampleRate: hello.audioSampleRate, channels: hello.audioChannels)
        }
        connection.onStatus = { status in
            if !status.live {
                video.reset()
                audio.reset()
            }
        }
        connection.onVideoConfig = { video.configure($0) }
        connection.onVideoFrame = { video.enqueue($0) }
        connection.onAudio = { audio.play($0) }
        connection.onDisconnect = {
            video.reset()
            audio.reset()
        }
    }

    func start() {
        connection.start()
    }

    /// Ends the connection and releases the audio session. `start()` resumes.
    func stop() {
        connection.stop()
        audio.stop()
        video.reset()
    }
}
