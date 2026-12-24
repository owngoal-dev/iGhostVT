//
//  main.swift
//  iGhostVT
//

// Before AppKit draws anything in the accent; see `MacAccentColor`.
MacAccentColor.install()

let appDelegate = AppDelegate()
NSApplication.shared.delegate = appDelegate
NSApplication.shared.run()
