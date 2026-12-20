import Foundation

/// One direction, at the receiver input. All losses are positive magnitudes.
/// Sensitivity comes from the receiver specification for the chosen modulation.
struct LinkBudget {
    let receivedDBm: Double
    let marginDB: Double
    let allowablePathLossDB: Double
    let remainingDB: Double

    init?(txDBm: Double, txGainDBi: Double, rxGainDBi: Double, equipmentLossDB: Double,
          pathLossDB: Double, sensitivityDBm: Double, reserveDB: Double) {
        guard [txDBm, txGainDBi, rxGainDBi, equipmentLossDB, pathLossDB, sensitivityDBm, reserveDB]
            .allSatisfy(\.isFinite), equipmentLossDB >= 0, pathLossDB >= 0, reserveDB >= 0 else { return nil }
        let beforePath = txDBm + txGainDBi + rxGainDBi - equipmentLossDB
        receivedDBm = beforePath - pathLossDB
        marginDB = receivedDBm - sensitivityDBm
        allowablePathLossDB = beforePath - sensitivityDBm - reserveDB
        remainingDB = marginDB - reserveDB
        guard [receivedDBm, marginDB, allowablePathLossDB, remainingDB].allSatisfy(\.isFinite) else { return nil }
    }
}
