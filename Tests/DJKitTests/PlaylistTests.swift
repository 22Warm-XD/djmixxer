import Testing
@testable import DJKit

private func song(_ id: String) -> Track { Track(source: .yandex(id: id, albumID: nil), title: id, artist: "a", duration: 100) }

@Test func likedPlaylistsJoinTheShelfOnce() {
    let mine = Playlist(owner: "1", kind: "3", title: "Моё", count: 2), friend = Playlist(owner: "2", kind: "3", title: "Карнавал", count: 9)
    let s = Playlist.shelf("1", mine: [mine], liked: [friend, mine, friend])
    #expect(s.map(\.title) == ["Мне нравится", "Моё", "Карнавал"])
    #expect(Playlist.shelf("1", mine: [], liked: []).count == 1)
}

@Test func playlistNewsCountsSongs() {
    let a = ["1", "2", "3"].map(song)
    #expect(Playlist.news(a, a) == nil)
    let more = Playlist.news(a, a + [song("4"), song("5")])
    #expect(more?.added == 2 && more?.gone == 0)
    let less = Playlist.news(a, [a[2], a[0]])
    #expect(less?.added == 0 && less?.gone == 1)
    let turned = Playlist.news(a, a.reversed())
    #expect(turned?.added == 0 && turned?.gone == 0)
}
