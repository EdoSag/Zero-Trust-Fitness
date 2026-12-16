allprojects {
    repositories {
        google()
        mavenCentral()
    }
}

val newBuildDir: Directory =
    rootProject.layout.buildDirectory
        .dir("../../build")
        .get()
rootProject.layout.buildDirectory.value(newBuildDir)

subprojects {
    val newSubprojectBuildDir: Directory = newBuildDir.dir(project.name)
    project.layout.buildDirectory.value(newSubprojectBuildDir)
}
subprojects {
    project.evaluationDependsOn(":app")
}

// home_widget asks for androidx.glance:glance-appwidget:1.+, which now picks
// a 1.3.0 alpha that needs every module using it to compile against API 37
// (home_widget compiles against 35). Keep Glance on its newest stable release.
subprojects {
    configurations.configureEach {
        resolutionStrategy.componentSelection.all {
            if (candidate.group == "androidx.glance" && candidate.version.contains('-')) {
                reject("Glance pre-release; keep the stable line")
            }
        }
    }
}

tasks.register<Delete>("clean") {
    delete(rootProject.layout.buildDirectory)
}
