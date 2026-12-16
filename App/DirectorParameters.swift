import Foundation

/// A model can amend only the generation knobs in this patch. Endpoint,
/// provider, model, sample count and cost controls stay with the caller.
struct DirectorParameters: Codable, Equatable {
    var width: Int? = nil
    var height: Int? = nil
    var steps: Int? = nil
    var scale: Double? = nil
    var rescale: Double? = nil
    var sampler: String? = nil
    var seed: UInt32? = nil
    var noiseSchedule: String? = nil

    func resolve(_ prior: GenerationParameters, settings: Settings) throws -> GenerationParameters {
        var next = prior
        if let width { next.width = width }
        if let height { next.height = height }
        if let steps { next.steps = steps }
        if let scale { next.scale = scale }
        if let rescale { next.rescale = rescale }
        if let sampler { next.sampler = sampler }
        if let seed { next.seed = seed }
        if let noiseSchedule { next.noiseSchedule = noiseSchedule }

        // Reuse the exact validation performed on the outbound request. In
        // particular, reject bad values instead of silently clamping them.
        let resolved = GenerationParameters.snapshot(try next.applying(to: settings))
        if settings.fixedOutputSize == true &&
            (resolved.width != settings.width || resolved.height != settings.height) {
            throw StudioError("尺寸已锁定，请保留用户设置的宽度和高度")
        }
        if settings.automaticParameters == false && resolved != GenerationParameters.snapshot(settings) {
            throw StudioError("用户已关闭模型调参，请保留当前生图设置")
        }
        return resolved
    }

    static func limits(_ settings: Settings) -> String {
        if settings.automaticParameters == false {
            return "用户已关闭自动调参，请省略 parameters。锁定值为 " + GenerationParameters.snapshot(settings).summary
        }
        let size = settings.fixedOutputSize == true
            ? "尺寸已锁定 width=\(settings.width), height=\(settings.height)"
            : "width、height 各 64–2048 且为 64 的倍数，增加像素前考虑费用"
        return """
        parameters 仅写需更改的字段，未写字段沿用所选对照图。\(size)。steps 整数 1–50，scale 0–10，rescale 0–1，seed 整数 0–4294967295。
        sampler 仅限 \(GenerationParameters.samplers.joined(separator:", "))。noiseSchedule 仅限 \(GenerationParameters.noiseSchedules.joined(separator:", "))。
        比较参数效果时尽量保持种子，依据可见差异决定保留、单项或组合实验。不要为追求高步数而增加消耗。
        """
    }
}
