import Combine
import Sparkle

extension SPUUpdater: AutomaticUpdateProviding {
    var automaticUpdateChanges: AnyPublisher<Void, Never> {
        publisher(for: \.automaticallyDownloadsUpdates, options: [.new])
            .map { _ in () }
            .merge(with: publisher(for: \.allowsAutomaticUpdates, options: [.new]).map { _ in () })
            .receive(on: RunLoop.main)
            .eraseToAnyPublisher()
    }
}
