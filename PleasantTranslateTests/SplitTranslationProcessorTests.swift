//
//  SplitTranslationProcessorTests.swift
//  PleasantTranslateTests
//
//  Created by Privat on 08.03.23.
//

import XCTest
@testable import PleasantTranslate

final class SplitTranslationProcessorTests: XCTestCase {
    let doc = PleasantTranslateDocument.sample
    lazy var preWasher = PrewashProcessor(inputProvider: nil, document: doc)
    lazy var processor = SplitTranslationsProcessor(inputProvider: preWasher, document: doc)

    func testSpaceAfterJoinedSenctences() async throws {
        doc.targetLanguage = GermanTargetLanguageHandler.self
        
        let line1 = "Why? Do you have somewhere else to be?"
        let line2 = "Me? No. Just wondered about the time."
        let subtitles: [Subtitle] = [
            .sample(withLines: [line1]),
            .sample(withLines: [line2]),
            .sample(withLines: ["Okay. Please get back to work now."]),
            .sample(withLines: ["Sure thing! I’ll get back to it."]),
        ]

        let source11 = try SentenceSource(subtitleIndex: 0, lineIndex: 0, range: XCTUnwrap(line1.range(of: "Why?")))
        let source12 = try SentenceSource(subtitleIndex: 0, lineIndex: 0, range: XCTUnwrap(line1.range(of: "Do you have somewhere else to be?")))
        let source21 = try SentenceSource(subtitleIndex: 1, lineIndex: 0, range: XCTUnwrap(line2.range(of: "Me?")))
        let source22 = try SentenceSource(subtitleIndex: 1, lineIndex: 0, range: XCTUnwrap(line2.range(of: "No.")))
        let source23 = try SentenceSource(subtitleIndex: 1, lineIndex: 0, range: XCTUnwrap(line2.range(of: "Just wondered about the time.")))
        let sentence11 = Sentence(text: "Warum?", extras: [], sources: [source11])
        let sentence12 = Sentence(text: "Müssen Sie woanders hin?", extras: [], sources: [source12])
        let sentence21 = Sentence(text: "Ich?", extras: [], sources: [source21])
        let sentence22 = Sentence(text: "Nein.", extras: [], sources: [source22])
        let sentence23 = Sentence(text: "Ich habe mich nur über die Uhrzeit gewundert.", extras: [], sources: [source23])
        let translations: ([Sentence], [Sentence]) = (
        [sentence11, sentence12, sentence21, sentence22, sentence23],
        [sentence11, sentence12, sentence21, sentence22, sentence23]
        )
                
        await preWasher.processAndCacheResultsForUnitTest(input: subtitles)

        let processed: [Subtitle] = try await processor.process(input: translations).extractSuccessResult()
        
        XCTAssertEqual(processed.count, 2)
        XCTAssertEqual(processed[safe: 0]?.lines[safe: 0], "Warum? Müssen Sie woanders hin?")
        XCTAssertEqual(processed[safe: 1]?.lines[safe: 0], "Ich? Nein.")
        XCTAssertEqual(processed[safe: 1]?.lines[safe: 1], "Ich habe mich nur über die Uhrzeit gewundert.")
    }

    func testVirtualSplitPreservesLineOffsetAcrossSentencesInSameSubtitle() async throws {
        doc.targetLanguage = GermanTargetLanguageHandler.self

        let line0 = "- It's the bloody Mandy and that boy. - Mum, where's"
        let line1 = "our presents? - Kensington, if theirs are here!"
        let subtitles: [Subtitle] = [
            .sample(withLines: [line0, line1]),
        ]

        let source1 = try SentenceSource(subtitleIndex: 0, lineIndex: 0, range: XCTUnwrap(line0.range(of: "It's the bloody Mandy and that boy.")))
        let source2a = try SentenceSource(subtitleIndex: 0, lineIndex: 0, range: XCTUnwrap(line0.range(of: "Mum, where's")))
        let source2b = try SentenceSource(subtitleIndex: 0, lineIndex: 1, range: XCTUnwrap(line1.range(of: "our presents?")))
        let source3 = try SentenceSource(subtitleIndex: 0, lineIndex: 1, range: XCTUnwrap(line1.range(of: "Kensington, if theirs are here!")))

        let sentence1 = Sentence(text: "Es ist die verdammte Mandy und dieser Junge.", extras: [.hyphened], sources: [source1])
        let sentence2 = Sentence(text: "Mama, wo sind unsere Geschenke?", extras: [.hyphened], sources: [source2a, source2b])
        let sentence3 = Sentence(text: "Kensington, wenn ihre hier sind!", extras: [.hyphened], sources: [source3])

        let translations: ([Sentence], [Sentence]) = (
            [sentence1, sentence2, sentence3],
            [sentence1, sentence2, sentence3]
        )

        await preWasher.processAndCacheResultsForUnitTest(input: subtitles)

        let processed: [Subtitle] = try await processor.process(input: translations).extractSuccessResult()

        XCTAssertEqual(processed.count, 1)
        XCTAssertEqual(processed[safe: 0]?.lines, [
            "- Es ist die verdammte Mandy und dieser Junge.",
            "- Mama, wo sind unsere Geschenke?",
            "- Kensington, wenn ihre hier sind!"
        ])
    }

    func testRebalanceMergesShortDialogueTurnsToMatchSourceLineCount() async throws {
        doc.targetLanguage = GermanTargetLanguageHandler.self

        let line0 = "- Who is it? - It's me."
        let line1 = "Wait! - Come in!"
        let subtitles: [Subtitle] = [
            .sample(withLines: [line0, line1]),
        ]

        let source1 = try SentenceSource(subtitleIndex: 0, lineIndex: 0, range: XCTUnwrap(line0.range(of: "Who is it?")))
        let source2 = try SentenceSource(subtitleIndex: 0, lineIndex: 0, range: XCTUnwrap(line0.range(of: "It's me.")))
        let source3 = try SentenceSource(subtitleIndex: 0, lineIndex: 1, range: XCTUnwrap(line1.range(of: "Wait!")))
        let source4 = try SentenceSource(subtitleIndex: 0, lineIndex: 1, range: XCTUnwrap(line1.range(of: "Come in!")))

        let sentence1 = Sentence(text: "Wer ist da draußen vor der Tür?", extras: [.hyphened], sources: [source1])
        let sentence2 = Sentence(text: "Ich bin es, dein Bruder!", extras: [.hyphened], sources: [source2, source3])
        let sentence3 = Sentence(text: "Komm rein!", extras: [.hyphened], sources: [source4])

        let translations: ([Sentence], [Sentence]) = (
            [sentence1, sentence2, sentence3],
            [sentence1, sentence2, sentence3]
        )

        await preWasher.processAndCacheResultsForUnitTest(input: subtitles)

        let processed: [Subtitle] = try await processor.process(input: translations).extractSuccessResult()

        XCTAssertEqual(processed.count, 1)
        XCTAssertEqual(processed[safe: 0]?.lines, [
            "- Wer ist da draußen vor der Tür?",
            "- Ich bin es, dein Bruder! - Komm rein!"
        ])
    }

    func testRebalanceMergesNonDialogueVirtualSplitToTwoLines() async throws {
        doc.targetLanguage = GermanTargetLanguageHandler.self

        let line0 = "First sentence is here. Second one"
        let line1 = "ends here."
        let subtitles: [Subtitle] = [
            .sample(withLines: [line0, line1]),
        ]

        let source1 = try SentenceSource(subtitleIndex: 0, lineIndex: 0, range: XCTUnwrap(line0.range(of: "First sentence is here.")))
        let source2a = try SentenceSource(subtitleIndex: 0, lineIndex: 0, range: XCTUnwrap(line0.range(of: "Second one")))
        let source2b = try SentenceSource(subtitleIndex: 0, lineIndex: 1, range: XCTUnwrap(line1.range(of: "ends here.")))

        let sentence1 = Sentence(text: "Der erste Satz ist ziemlich lang geworden.", extras: [], sources: [source1])
        let sentence2 = Sentence(text: "Der zweite endet hier.", extras: [], sources: [source2a, source2b])

        let translations: ([Sentence], [Sentence]) = (
            [sentence1, sentence2],
            [sentence1, sentence2]
        )

        await preWasher.processAndCacheResultsForUnitTest(input: subtitles)

        let processed: [Subtitle] = try await processor.process(input: translations).extractSuccessResult()

        XCTAssertEqual(processed.count, 1)
        XCTAssertEqual(processed[safe: 0]?.lines, [
            "Der erste Satz ist ziemlich lang geworden.",
            "Der zweite endet hier."
        ])
    }

    func testRebalanceDoesNotSplitBeforeExclamationOrQuestionMark() async throws {
        doc.targetLanguage = GermanTargetLanguageHandler.self

        let line0 = "- Mum, it's the wrong parcel."
        let line1 = "- No, it's addressed! It's definitely for us."
        let subtitles: [Subtitle] = [
            .sample(withLines: [line0, line1]),
        ]

        let source1 = try SentenceSource(subtitleIndex: 0, lineIndex: 0, range: XCTUnwrap(line0.range(of: "Mum, it's the wrong parcel.")))
        let source2 = try SentenceSource(subtitleIndex: 0, lineIndex: 1, range: XCTUnwrap(line1.range(of: "No, it's addressed!")))
        let source3 = try SentenceSource(subtitleIndex: 0, lineIndex: 1, range: XCTUnwrap(line1.range(of: "It's definitely for us.")))

        let sentence1 = Sentence(text: "Mama, das ist das falsche Paket.", extras: [.hyphened], sources: [source1])
        let sentence2 = Sentence(text: "Nein, es wurde adressiert!", extras: [.hyphened], sources: [source2])
        let sentence3 = Sentence(text: "Es ist definitiv für uns.", extras: [], sources: [source3])

        let translations: ([Sentence], [Sentence]) = (
            [sentence1, sentence2, sentence3],
            [sentence1, sentence2, sentence3]
        )

        await preWasher.processAndCacheResultsForUnitTest(input: subtitles)

        let processed: [Subtitle] = try await processor.process(input: translations).extractSuccessResult()

        XCTAssertEqual(processed.count, 1)
        XCTAssertEqual(processed[safe: 0]?.lines, [
            "- Mama, das ist das falsche Paket.",
            "- Nein, es wurde adressiert!",
            "Es ist definitiv für uns."
        ])
    }
}
