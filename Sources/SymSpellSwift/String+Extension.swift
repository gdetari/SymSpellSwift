//
// String+Extension.swift
// SymSpellSwift
//
// Created by Gabor Detari gabor@detari.dev
// Copyright (c) 2024 Gabor Detari. All rights reserved.
//

extension String {
    func distanceDamerauLevenshtein(between target: String) -> Int {
        guard !isEmpty else { return target.count }
        guard !target.isEmpty else { return count }
        guard self != target else { return 0 }
        return LinearSpaceDamerauLevenshtein.distance(Array(self), Array(target))
    }
}
