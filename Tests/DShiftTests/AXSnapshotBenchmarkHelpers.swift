import Foundation

func baselineNSOrderedSetDedup(_ texts: [String]) -> [String] {
    Array(NSOrderedSet(array: texts)).compactMap { $0 as? String }
}
