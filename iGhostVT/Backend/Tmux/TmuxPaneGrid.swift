struct TmuxPaneGrid: Equatable, CustomStringConvertible {
    let columns: Int
    let rows: Int

    var description: String { "\(columns)x\(rows)" }

    func canReplay(view: Self?, engine: Self?) -> Bool {
        view == self && engine == self
    }
}
