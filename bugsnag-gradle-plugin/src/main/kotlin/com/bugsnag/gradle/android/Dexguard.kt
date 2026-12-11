package com.bugsnag.gradle.android

import org.gradle.api.Project
import org.gradle.api.file.RegularFile
import org.gradle.api.provider.Provider

internal fun Project.hasDexguardPlugin(): Boolean {
    return pluginManager.hasPlugin("dexguard")
}

/**
 * DexGuard writes its mapping file to `build/outputs/dexguard/mapping/<variant>/mapping.txt` instead of
 * the AGP default (`build/outputs/mapping/<variant>/mapping.txt`). Some DexGuard setups add an
 * `apk` / `bundle` directory level, so those locations are checked too. The location is resolved
 * lazily when the upload task runs, after DexGuard has produced the file.
 */
internal fun Project.getDexguardMappingFile(variantName: String): Provider<RegularFile> {
    return layout.buildDirectory.map { buildDir ->
        val candidates = listOf(
            "outputs/dexguard/mapping/$variantName/mapping.txt",
            "outputs/dexguard/mapping/apk/$variantName/mapping.txt",
            "outputs/dexguard/mapping/bundle/$variantName/mapping.txt",
        ).map { buildDir.file(it) }

        candidates.firstOrNull { it.asFile.exists() } ?: candidates.first()
    }
}

/**
 * Returns `true` if [taskName] looks like one of DexGuard's processing tasks for [variantName]
 * (for example `dexguardApkRelease` or `dexguardAabRelease`).
 */
internal fun isDexguardTaskFor(taskName: String, variantName: String): Boolean {
    return taskName.startsWith("dexguard", ignoreCase = true) &&
        taskName.endsWith(variantName, ignoreCase = true)
}
