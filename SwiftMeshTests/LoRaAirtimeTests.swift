import Testing
@testable import SwiftMesh

struct LoRaAirtimeTests {
    @Test func explicitHeaderCRC() throws {
        let fast = try #require(LoRaAirtime(bytes: 20, bandwidthKHz: 125, sf: 7, codingRate: 5))
        #expect(fast.payloadSymbols == 43)
        #expect(!fast.lowDataRateOptimization)
        #expect(abs(fast.milliseconds - 56.576) < 0.000001)
        let slow = try #require(LoRaAirtime(bytes: 20, bandwidthKHz: 125, sf: 12, codingRate: 5))
        #expect(slow.lowDataRateOptimization)
        #expect(slow.payloadSymbols == 28)
        #expect(abs(slow.milliseconds - 1318.912) < 0.000001)
    }

    @Test func boundaries() {
        #expect(LoRaAirtime(bytes: 0, bandwidthKHz: 125, sf: 7, codingRate: 5) == nil)
        #expect(LoRaAirtime(bytes: 256, bandwidthKHz: 125, sf: 7, codingRate: 5) == nil)
        #expect(LoRaAirtime(bytes: 1, bandwidthKHz: .nan, sf: 7, codingRate: 5) == nil)
        #expect(LoRaAirtime(bytes: 1, bandwidthKHz: 125, sf: 6, codingRate: 5) == nil)
        #expect(LoRaAirtime(bytes: 1, bandwidthKHz: 125, sf: 7, codingRate: 4) == nil)
        #expect(LoRaAirtime(bytes: 1, bandwidthKHz: 125, sf: 7, codingRate: 5, preamble: 5) == nil)
        #expect(LoRaAirtime(bytes: 1, bandwidthKHz: 125, sf: 11, codingRate: 8)?.lowDataRateOptimization == true)
        #expect(LoRaAirtime(bytes: 1, bandwidthKHz: 250, sf: 11, codingRate: 8)?.lowDataRateOptimization == false)
    }
}

extension LoRaAirtimeTests {
    @Test func exactOptimizationThreshold() throws {
        let exact = try #require(LoRaAirtime(bytes: 20, bandwidthKHz: 128, sf: 11, codingRate: 5))
        let over = try #require(LoRaAirtime(bytes: 20, bandwidthKHz: 127.99, sf: 11, codingRate: 5))
        #expect(!exact.lowDataRateOptimization)
        #expect(exact.milliseconds == 644)
        #expect(over.lowDataRateOptimization)
        #expect(over.payloadSymbols == 33)
    }

    @Test func extremesAndImpossibleLoad() throws {
        let short = try #require(LoRaAirtime(bytes: 1, bandwidthKHz: 500, sf: 7, codingRate: 5, preamble: 6))
        let long = try #require(LoRaAirtime(bytes: 255, bandwidthKHz: 7.8, sf: 12, codingRate: 8, preamble: 256))
        #expect(abs(short.milliseconds - 5.952) < 0.000001)
        #expect(abs(long.milliseconds - 355117.948718) < 0.000001)
        #expect(short.hourlyShare(packets: 0) == 0)
        #expect(long.hourlyShare(packets: 10) < 1)
        #expect(long.hourlyShare(packets: 11) > 1)
    }
}

struct LinkBudgetTests {
    @Test func gainsLossesAndReserve() throws {
        let result = try #require(LinkBudget(txDBm: 14, txGainDBi: 2.5, rxGainDBi: 3,
                                             equipmentLossDB: 1.5, pathLossDB: 120,
                                             sensitivityDBm: -130, reserveDB: 10))
        #expect(result.receivedDBm == -102)
        #expect(result.marginDB == 28)
        #expect(result.allowablePathLossDB == 138)
        #expect(result.remainingDB == 18)
    }

    @Test func deficitIsSigned() throws {
        for loss in [120.0, 130.0, 135.0] {
            let budget = try #require(LinkBudget(txDBm: 0, txGainDBi: -2, rxGainDBi: 2, equipmentLossDB: 0,
                                                 pathLossDB: loss, sensitivityDBm: -130, reserveDB: 10))
            #expect(budget.remainingDB == 120 - loss)
            #expect(budget.marginDB == 130 - loss)
        }
    }

    @Test func invalidAssumptions() {
        func estimate(tx: Double = 14, cables: Double = 0, path: Double = 120, reserve: Double = 10) -> LinkBudget? {
            LinkBudget(txDBm: tx, txGainDBi: 0, rxGainDBi: 0, equipmentLossDB: cables,
                       pathLossDB: path, sensitivityDBm: -130, reserveDB: reserve)
        }
        #expect(estimate(tx: .nan) == nil)
        #expect(estimate(path: .infinity) == nil)
        #expect(estimate(cables: -1) == nil)
        #expect(estimate(path: -1) == nil)
        #expect(estimate(reserve: -1) == nil)
        #expect(estimate(tx: -.greatestFiniteMagnitude, path: .greatestFiniteMagnitude) == nil)
    }
}

extension LoRaAirtimeTests {
    @Test func photoAndVoiceBudgets() throws {
        #expect(MediaAirtime.photo(bytes: 0) == nil)
        #expect(MediaAirtime.photo(bytes: 60_001) == nil)
        #expect(MediaAirtime.photo(bytes: 148)?.payloadSizes == [20, 163])
        #expect(MediaAirtime.photo(bytes: 149)?.payloadSizes == [20, 163, 16])
        #expect(MediaAirtime.photo(bytes: 60_000)?.packets == 407)
        #expect(MediaAirtime.voice1200(seconds: 0) == nil)
        #expect(MediaAirtime.voice1200(seconds: 61) == nil)
        #expect(MediaAirtime.voice1200(seconds: 2)?.payloadSizes == [162, 150])
        let voice = try #require(MediaAirtime.voice1200(seconds: 5))
        #expect(voice.payloadSizes == [162, 162, 162, 162, 132])
        #expect(voice.seconds(bandwidthKHz: 0, sf: 7, codingRate: 5) == nil)
        let seconds = try #require(voice.seconds(bandwidthKHz: 125, sf: 7, codingRate: 5))
        let full = try #require(LoRaAirtime(bytes: 162, bandwidthKHz: 125, sf: 7, codingRate: 5))
        let last = try #require(LoRaAirtime(bytes: 132, bandwidthKHz: 125, sf: 7, codingRate: 5))
        #expect(abs(seconds * 1000 - (4 * full.milliseconds + last.milliseconds)) < 0.0001)
    }
}
