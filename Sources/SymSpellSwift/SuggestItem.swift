//
// SuggestItem.swift
// SymSpellSwift
//
// Created by Gabor Detari gabor@detari.dev
// Copyright (c) 2024 Gabor Detari. All rights reserved.
//

/// Spelling suggestion returned from lookup. Equality and hashing include all fields.
/// Comparison orders by distance, descending frequency, then term.
public struct SuggestItem: Comparable, Hashable {
    /// The suggested correctly spelled word
    public var term = ""
    /// Edit distance between searched for word and suggestion.
    public var distance = 0
    /// Frequency of suggestion in the dictionary (a measure of how common the word is)
    public var count = 0

    public static func < (lhs: SuggestItem, rhs: SuggestItem) -> Bool {
        if lhs.distance != rhs.distance { return lhs.distance < rhs.distance }
        if lhs.count != rhs.count { return lhs.count > rhs.count }
        return lhs.term < rhs.term
    }
}
