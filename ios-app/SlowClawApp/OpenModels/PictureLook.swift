import Foundation

/// How the pictures of one story are made. The open model takes the look that fits the story, and the looks of the last
/// stories are not offered, so that the Feed does not repeat itself. Tried on published pieces before it was built.
enum PictureLook: String, CaseIterable {
    case painted, ink, lino, paper, clay, photo

    /// What it suits, for the model that chooses.
    var suits: String {
        switch self {
        case .painted: return "gouache from a picture book, for warmth, memory, people and places"
        case .ink: return "loose ink lines and a little watercolour, for humour, tenderness and small everyday moments"
        case .lino: return "linocut in two inks, for a strong claim, conflict, work, history or a fable"
        case .paper: return "layers of torn and cut paper, for nature, dreams and how things are built up"
        case .clay: return "a small handmade set of clay and cardboard, for play, odd ideas and explaining how something works"
        case .photo: return "a quiet photograph on film, for real places and things, silence and distance; people only from behind or far away"
        }
    }

    /// What the painter is told.
    var style: String {
        switch self {
        case .painted: return "Hand painted gouache illustration from a picture book, visible brush strokes, soft matte colours."
        case .ink: return "Loose ink line drawing with sparse watercolour washes, much left unpainted, tender and humorous like a magazine cartoon, on dusk blue tinted paper."
        case .lino: return "Linocut print, bold carved lines, two inks only, the two strongest colours named below, on warm cream paper texture, but dark calm upper half."
        case .paper: return "Layered cut paper collage, torn edges, visible paper fibre, soft shadows between the layers."
        case .clay: return "Handmade stop motion scene built from clay and cardboard, miniature set, soft studio light, shallow depth of field."
        case .photo: return "Quiet cinematic photograph on 35mm film, natural grain, evening light, muted colours, realistic. No faces."
        }
    }

    private static let clean = "The picture fills the whole frame, no border. Only the people named in the sentence are in it. No text, letters, numbers, logos or price tags anywhere."
    /// Words are set on the upper half later.
    static let underWords = "Upright picture. Everything that matters is in the lower half; the upper half is calm and empty, one quiet dark tone such as a dark sky or wall, with nothing on it. \(clean)"
    /// The words are spoken.
    static let alone = "Upright picture, calm and clear, the subject large and close to the middle. \(clean)"
    static let sameSeries = "Use the reference picture only for the way of painting, the colours, the light, and the place, people and things that come back. Do not copy its scene. Make a new picture of this: "

    /// `used`: the looks of earlier stories, the newest first. The last two rest, and one whose story was disliked rests longer.
    static func offer(after used: [(look: String, disliked: Bool)]) -> [PictureLook] {
        let resting = Set(used.prefix(2).map(\.look) + used.prefix(6).filter(\.disliked).map(\.look))
        let rest = allCases.filter { !resting.contains($0.rawValue) }
        return rest.count >= 2 ? rest : allCases.filter { $0.rawValue != used.first?.look }
    }

    /// For the rules of the request that writes the story.
    static func choice(_ looks: [PictureLook]) -> String {
        "- Choose the look for all pictures in \"look\", the one that fits the feeling of this story best: \(looks.map { "\($0.rawValue) (\($0.suits))" }.joined(separator: "; "))."
    }
}
