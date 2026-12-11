#Requires -Version 5.1

BeforeAll {
    $script:RepoRoot = (Resolve-Path (Join-Path $PSScriptRoot '../..')).Path
    $script:BuildPs1 = Join-Path $script:RepoRoot 'templates/build.ps1'
    $script:WinCtxPs1 = Join-Path $script:RepoRoot 'setup/windows-context.ps1'
    $script:SetupWslPs1 = Join-Path $script:RepoRoot 'setup/setup-wsl.ps1'

    $global:stokePesterState = @{
        DockerCalls    = New-Object System.Collections.Generic.List[string]
        StatusRc       = 0
        ListOut        = @('TestDistro')
        ProbeOut       = '28.1.1'
        ProbeRc        = 0
        DaemonConflict = 0
        DropInRc       = 0
        InspectRc      = 1
        UseRc          = 0
        CreateRc       = 0
        RmRc           = 0
    }

    function global:docker {
        $joined = ($args -join ' ')
        $global:stokePesterState.DockerCalls.Add($joined) | Out-Null
        if ($args.Count -ge 2 -and $args[0] -eq 'context') {
            switch ($args[1]) {
                'inspect' { $global:LASTEXITCODE = $global:stokePesterState.InspectRc; return }
                'create'  { $global:LASTEXITCODE = $global:stokePesterState.CreateRc;  return }
                'use'     { $global:LASTEXITCODE = $global:stokePesterState.UseRc;     return }
                'rm'      { $global:LASTEXITCODE = $global:stokePesterState.RmRc;      return }
            }
        }
        $global:LASTEXITCODE = 0
    }

    function global:wsl {
        $joined = ($args -join ' ')
        if ($args.Count -ge 1 -and $args[0] -eq '--status') {
            $global:LASTEXITCODE = $global:stokePesterState.StatusRc
            return
        }
        if ($args.Count -ge 1 -and $args[0] -eq '-l') {
            $global:LASTEXITCODE = 0
            return $global:stokePesterState.ListOut
        }
        if ($args.Count -ge 1 -and $args[0] -eq '--shutdown') {
            $global:LASTEXITCODE = 0
            return
        }
        if ($joined -match 'daemon\.json') {
            $global:LASTEXITCODE = 0
            if ($global:stokePesterState.DaemonConflict -eq 1) { return 'CONFLICT' }
            return 'OK'
        }
        if ($joined -match 'version --format') {
            $global:LASTEXITCODE = $global:stokePesterState.ProbeRc
            return $global:stokePesterState.ProbeOut
        }
        if ($joined -match 'kit-tcp\.conf') {
            $global:LASTEXITCODE = $global:stokePesterState.DropInRc
            return
        }
        $global:LASTEXITCODE = 0
    }
}

AfterAll {
    Remove-Item Function:\global:docker -ErrorAction SilentlyContinue
    Remove-Item Function:\global:wsl -ErrorAction SilentlyContinue
    Remove-Variable -Name stokePesterState -Scope Global -ErrorAction SilentlyContinue
}

Describe 'templates/build.ps1' {
    BeforeEach {
        $global:stokePesterState.DockerCalls.Clear()
        $script:savedEnv = @{
            CACHE_REF      = $env:CACHE_REF
            CACHE_MODE     = $env:CACHE_MODE
            CACHE_FROM_REF = $env:CACHE_FROM_REF
            CACHE_TO_REF   = $env:CACHE_TO_REF
            PUSH           = $env:PUSH
            IMAGE          = $env:IMAGE
            DOCKERFILE     = $env:DOCKERFILE
            CONTEXT        = $env:CONTEXT
        }
        Remove-Item Env:CACHE_REF, Env:CACHE_MODE, Env:CACHE_FROM_REF, Env:CACHE_TO_REF, Env:PUSH, Env:IMAGE, Env:DOCKERFILE, Env:CONTEXT -ErrorAction SilentlyContinue
        $script:TempBase = Join-Path ([System.IO.Path]::GetTempPath()) ('stoke-pester-' + [guid]::NewGuid().ToString('N'))
        New-Item -ItemType Directory -Path $script:TempBase | Out-Null
    }

    AfterEach {
        foreach ($k in $script:savedEnv.Keys) {
            if ($null -eq $script:savedEnv[$k]) {
                Remove-Item "Env:$k" -ErrorAction SilentlyContinue
            } else {
                Set-Item "Env:$k" -Value $script:savedEnv[$k]
            }
        }
        Remove-Item -LiteralPath $script:TempBase -Recurse -Force -ErrorAction SilentlyContinue
    }

    It 'derives a lowercased default CACHE_REF from directory name' {
        $proj = Join-Path $script:TempBase 'My_App'
        New-Item -ItemType Directory -Path $proj | Out-Null
        Set-Content -LiteralPath (Join-Path $proj 'Dockerfile') -Value 'FROM scratch'
        Push-Location $proj
        try {
            & $script:BuildPs1
        } finally {
            Pop-Location
        }
        $global:stokePesterState.DockerCalls.Count | Should -Be 1
        $global:stokePesterState.DockerCalls[0] | Should -Match 'ref=127\.0\.0\.1:5000/my_app:buildcache,mode=max'
        $global:stokePesterState.DockerCalls[0] | Should -Match '--load'
    }

    It 'honors .env PUSH=1 and overrides with explicit -Push 0 and env PUSH=0' {
        $proj = Join-Path $script:TempBase 'push-test'
        New-Item -ItemType Directory -Path $proj | Out-Null
        Set-Content -LiteralPath (Join-Path $proj 'Dockerfile') -Value 'FROM scratch'
        Set-Content -LiteralPath (Join-Path $proj '.env') -Value @(
            'CACHE_REF="127.0.0.1:5000/quoted:buildcache"'
            'PUSH=1'
            'IMAGE=127.0.0.1:5000/push-test:1'
        )
        Push-Location $proj
        try {
            & $script:BuildPs1
            $global:stokePesterState.DockerCalls[-1] | Should -Match '--push'
            $global:stokePesterState.DockerCalls[-1] | Should -Match 'ref=127\.0\.0\.1:5000/quoted:buildcache'

            & $script:BuildPs1 -Push '0'
            $global:stokePesterState.DockerCalls[-1] | Should -Match '--load'

            $env:PUSH = '0'
            & $script:BuildPs1 -ExtraArgs @('--target', 'prod')
            $global:stokePesterState.DockerCalls[-1] | Should -Match '--load'
            $global:stokePesterState.DockerCalls[-1] | Should -Match '--target prod'
        } finally {
            Pop-Location
        }
    }

    It 'rejects option injection and invalid inputs before calling docker' {
        $proj = Join-Path $script:TempBase 'bad-inputs'
        New-Item -ItemType Directory -Path $proj | Out-Null
        Set-Content -LiteralPath (Join-Path $proj 'Dockerfile') -Value 'FROM scratch'
        Push-Location $proj
        try {
            { & $script:BuildPs1 -CacheRef 'x,type=local,dest=/tmp/out' } | Should -Throw '*Invalid CACHE_REF*'
            { & $script:BuildPs1 -Push 'true' } | Should -Throw '*must be 0 or 1*'
            { & $script:BuildPs1 -Context '--output=type=local' } | Should -Throw "*must not start with '-'*"
            { & $script:BuildPs1 -CacheMode 'bogus' } | Should -Throw '*Invalid CACHE_MODE*'
            { & $script:BuildPs1 -CacheMode 'ro' -CacheToRef '127.0.0.1:5000/nope:buildcache' } | Should -Throw '*CACHE_TO_REF*'
            { & $script:BuildPs1 -CacheMode 'off' -CacheFromRef 'ghcr.io/org/app:buildcache' } | Should -Throw '*CACHE_MODE=off*'
            { & $script:BuildPs1 -CacheFromRef 'x,type=local' } | Should -Throw '*Invalid CACHE_FROM_REF*'
            { & $script:BuildPs1 -CacheToRef 'x,type=local' } | Should -Throw '*Invalid CACHE_TO_REF*'
        } finally {
            Pop-Location
        }
        $global:stokePesterState.DockerCalls.Count | Should -Be 0
    }

    It 'supports CacheMode ro, off, split refs, and Push independence' {
        $proj = Join-Path $script:TempBase 'cache-modes'
        New-Item -ItemType Directory -Path $proj | Out-Null
        Set-Content -LiteralPath (Join-Path $proj 'Dockerfile') -Value 'FROM scratch'
        Push-Location $proj
        try {
            & $script:BuildPs1 -CacheMode 'ro' -CacheRef 'ghcr.io/org/app:buildcache'
            $global:stokePesterState.DockerCalls[-1] | Should -Match '--cache-from=type=registry,ref=ghcr\.io/org/app:buildcache'
            $global:stokePesterState.DockerCalls[-1] | Should -Not -Match '--cache-to'
            $global:stokePesterState.DockerCalls[-1] | Should -Match '--load'

            & $script:BuildPs1 -CacheMode 'ro' -CacheFromRef 'ghcr.io/org/app:buildcache' -Push '1' -Image 'ghcr.io/org/app:sha1'
            $global:stokePesterState.DockerCalls[-1] | Should -Match '--push'
            $global:stokePesterState.DockerCalls[-1] | Should -Not -Match '--cache-to'

            & $script:BuildPs1 -CacheFromRef 'ghcr.io/org/app:buildcache'
            $global:stokePesterState.DockerCalls[-1] | Should -Match '--cache-from=type=registry,ref=ghcr\.io/org/app:buildcache'
            $global:stokePesterState.DockerCalls[-1] | Should -Match '--cache-to=type=registry,ref=127\.0\.0\.1:5000/cache-modes:buildcache,mode=max'

            & $script:BuildPs1 -CacheMode 'off'
            $global:stokePesterState.DockerCalls[-1] | Should -Not -Match '--cache-from'
            $global:stokePesterState.DockerCalls[-1] | Should -Not -Match '--cache-to'
        } finally {
            Pop-Location
        }
    }

    It 'redacts --build-arg and --secret values from console trace while passing verbatim to docker' {
        $proj = Join-Path $script:TempBase 'redact-test'
        New-Item -ItemType Directory -Path $proj | Out-Null
        Set-Content -LiteralPath (Join-Path $proj 'Dockerfile') -Value 'FROM scratch'
        Push-Location $proj
        try {
            $out = & $script:BuildPs1 -ExtraArgs @('--build-arg', 'API_TOKEN=supersecret', '--secret', 'id=tok,src=/tmp/secretfile') 6>&1 | Out-String
            $out | Should -Not -Match 'supersecret'
            $out | Should -Not -Match '/tmp/secretfile'
            $global:stokePesterState.DockerCalls[-1] | Should -Match 'API_TOKEN=supersecret'
            $global:stokePesterState.DockerCalls[-1] | Should -Match 'id=tok,src=/tmp/secretfile'
        } finally {
            Pop-Location
        }
    }
}

Describe 'setup/windows-context.ps1' {
    BeforeEach {
        $global:stokePesterState.DockerCalls.Clear()
        $global:stokePesterState.StatusRc = 0
        $global:stokePesterState.ListOut = @('TestDistro')
        $global:stokePesterState.ProbeOut = '28.1.1'
        $global:stokePesterState.ProbeRc = 0
        $global:stokePesterState.DaemonConflict = 0
        $global:stokePesterState.DropInRc = 0
        $global:stokePesterState.InspectRc = 1
        $global:stokePesterState.CreateRc = 0
        $global:stokePesterState.UseRc = 0
        $global:stokePesterState.RmRc = 0
    }

    It 'previews UNAUTHENTICATED/ROOT-EQUIVALENT warning in -DryRun without calling docker' {
        $out = & $script:WinCtxPs1 -Distro TestDistro -DryRun 6>&1 | Out-String
        $out | Should -Match 'UNAUTHENTICATED'
        $out | Should -Match 'ROOT-EQUIVALENT'
        $global:stokePesterState.DockerCalls.Count | Should -Be 0
    }

    It 'separates -Undo and -SetDefault via ParameterSet' {
        { & $script:WinCtxPs1 -Distro TestDistro -Undo -SetDefault -DryRun } | Should -Throw
    }

    It 'rejects listener connection errors even when they contain digits' {
        $global:stokePesterState.ProbeOut = 'Cannot connect to the Docker daemon at tcp://127.0.0.1:2375'
        $global:stokePesterState.ProbeRc = 1
        { & $script:WinCtxPs1 -Distro TestDistro -Yes } | Should -Throw '*Listener verification failed*'
    }

    It 'rejects conflicting hosts in daemon.json' {
        $global:stokePesterState.DaemonConflict = 1
        { & $script:WinCtxPs1 -Distro TestDistro -Yes } | Should -Throw '*Conflicting*hosts*'
    }

    It 'creates and selects kit-wsl context when listener responds with version' {
        & $script:WinCtxPs1 -Distro TestDistro -Yes -SetDefault
        ($global:stokePesterState.DockerCalls -join "`n") | Should -Match 'context create kit-wsl'
        ($global:stokePesterState.DockerCalls -join "`n") | Should -Match 'context use kit-wsl'
    }

    It 'propagates native failures on Invoke-InDistro (-Undo) and docker context use' {
        $global:stokePesterState.DropInRc = 1
        { & $script:WinCtxPs1 -Distro TestDistro -Undo -Yes } | Should -Throw '*Command failed inside distro*'
        $global:stokePesterState.DropInRc = 0

        $global:stokePesterState.InspectRc = 0
        $global:stokePesterState.UseRc = 1
        { & $script:WinCtxPs1 -Distro TestDistro -Yes -SetDefault } | Should -Throw '*docker context use kit-wsl failed*'
    }
}

Describe 'setup/setup-wsl.ps1' {
    BeforeEach {
        $global:stokePesterState.StatusRc = 0
        $global:stokePesterState.ListOut = @('TestDistro')
    }

    It 'validates MemoryGB, Processors, and SwapGB ranges' {
        { & $script:SetupWslPs1 -DryRun -MemoryGB 0 } | Should -Throw
        { & $script:SetupWslPs1 -DryRun -Processors 0 } | Should -Throw
        { & $script:SetupWslPs1 -DryRun -SwapGB -1 } | Should -Throw
    }

    It 'runs -DryRun without Admin and skips wsl --shutdown with -SkipWslConfig' {
        $out = & $script:SetupWslPs1 -Distro TestDistro -SkipWslConfig -DryRun -WslConfigPath 'unused.wslconfig' 6>&1 | Out-String
        $out | Should -Not -Match '\[DRY-RUN\] wsl --shutdown'
        $out | Should -Match 'skipping wsl --shutdown'
    }

    It 'detects missing WSL via wsl --status exit code' {
        $global:stokePesterState.StatusRc = 1
        $out = & $script:SetupWslPs1 -Distro TestDistro -DryRun -WslConfigPath 'unused.wslconfig' 6>&1 | Out-String
        $out | Should -Match '\[DRY-RUN\] wsl --install --no-distribution'
    }
}
