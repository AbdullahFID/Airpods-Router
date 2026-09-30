//
//  Log.swift
//  AirPodsRouter
//
//  Unified-logging channels. `print` from a menu-bar app goes nowhere, so the
//  README's `log stream` recipe only works through os.Logger. Messages keep the
//  "[AudioRouter]"-style tags so that predicate still matches.
//

import os

nonisolated enum Log {
    private static let subsystem = "KhanStudios.AirPodsRouter"

    static let router = Logger(subsystem: subsystem, category: "AudioRouter")
    static let status = Logger(subsystem: subsystem, category: "AirPodsStatus")
    static let app    = Logger(subsystem: subsystem, category: "App")
}
