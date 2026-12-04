{
  description = "Personal NixOS + nix-darwin Configuration";

  inputs = {
    # mynixos - Typed functional DSL providing all dependencies.
    # Tracked from GitHub rather than a local path so the same lock resolves on
    # every host (the Linux boxes and the Mac). To iterate on the DSL locally:
    #   nixos-rebuild/darwin-rebuild ... --override-input mynixos ~/Code/mynixos
    mynixos = {
      url = "git+file:///home/logger/Code/logger/mynixos?rev=aadd02a430c57bc8831029000411f0ebb53eb125"; # the local checkout
      # vogix comes from flake's own input below (owner, 2026-11-28).
      inputs.vogix.follows = "vogix";
    };
    # vogix, ahead of mynixos's pin: the owner brings vogix v1 onto the hosts
    # through this input (2026-11-28), with no mynixos edits. Pinned by commit
    # on origin master until cops tags vogix; mynixos's own vogix input follows
    # it, and vogix's inputs follow mynixos's as mynixos sets them, so the lock
    # keeps one nixpkgs and one home-manager.
    vogix = {
      url = "git+file:///home/logger/Code/logger/vogix?rev=4a8fc91fd9ae1bae581af6ffdd85fa4af9553c3c"; # the local checkout
      inputs = {
        nixpkgs.follows = "mynixos/nixpkgs";
        home-manager.follows = "mynixos/home-manager";
        rust-overlay.follows = "mynixos/lanzaboote/rust-overlay";
        devenv.inputs.git-hooks.follows = "mynixos/git-hooks";
      };
    };
    # team: a repo's .ai/teams seats as background Claude sessions, from its own repo. Pinned by commit
    # on its main line; not a flake: the package is its package.nix.
    team = {
      url = "git+file:///home/logger/Code/logger/team?rev=e19420a94532a24e89e534ee25f9589167b247c8"; # the local checkout
      flake = false;
    };
    # One nixpkgs for everything here: mynixos's. A follows adds no lock node,
    # so the lock keeps a single nixpkgs (baud's own pins aside).
    nixpkgs.follows = "mynixos/nixpkgs";
    # yoga's amdgpu test kernel - built from the amdgpu-vm-tlb-event-driven branch
    # of the i-am-logger/linux fork instead of per-host .patch files (see
    # systems/yoga; flake=false => tracked files only). On a github fork rather
    # than a local checkout so it resolves on every host, not just where the
    # branch is checked out. Linux-only: the Mac never forces this input.
    yoga-kernel = {
      url = "github:i-am-logger/linux/amdgpu-vm-tlb-event-driven";
      flake = false;
    };
  };

  outputs =
    { self
    , mynixos
    , nixpkgs
    , yoga-kernel
    , team
    , ...
    }:
    let
      inherit (nixpkgs) lib;
      pkgs = import nixpkgs { system = "x86_64-linux"; };
      # The flake's own checks, each a function of its data (checks/*.nix).
      check = lib.genAttrs [ "persisted-covers" "claude-accounts-file" "vogix-v1-host" "fail-in-build" "trusted-users" "monitor-one-writer" "display-export-nix" "boot-order" "data-disk" "home-package" "desktop-p0" ]
        (n: pkgs.callPackage (./checks + "/${n}.nix") { });
      # A minimal mynixos host (mynixos tests/lib.nix's recipe) with one extra
      # module, evaluated: its config.
      evalHost = m: (nixpkgs.lib.nixosSystem {
        specialArgs = {
          inputs = mynixos.inputs;
          self = mynixos;
          inherit (mynixos.inputs) disko impermanence vogix lanzaboote sops-nix;
        };
        modules = [
          mynixos.nixosModules.default
          mynixos.inputs.home-manager.nixosModules.home-manager
          mynixos.inputs.sops-nix.nixosModules.sops
          {
            boot.loader.grub.devices = [ "nodev" ];
            fileSystems."/" = { device = "tmpfs"; fsType = "tmpfs"; };
            system.stateVersion = "24.11";
            users.allowNoPasswordLogin = true;
            nixpkgs.hostPlatform = "x86_64-linux";
            home-manager.sharedModules = [{ home.stateVersion = "24.11"; }];
          }
          m
        ];
      }).config;
      # A host's persisted directories for logger, as paths under ~.
      persistedDirs = c: lib.concatMap
        (p: map (d: d.directory) (p.users.logger.directories or [ ]))
        (lib.attrValues c.environment.persistence);
      darwinPkgs = import nixpkgs { system = "aarch64-darwin"; };
    in
    {
      # TODO: move to mynixos
      formatter = {
        x86_64-linux = pkgs.nixpkgs-fmt;
        aarch64-darwin = darwinPkgs.nixpkgs-fmt;
      };

      nixosConfigurations = {
        # HOSTS YOU CAN INSTALL, and only those.
        #
        # The radicle seed and CI builder are machines too, but they are not
        # hosts: they have no disk, so no bootable toplevel, and they are run as
        # containers by whichever host declares them in
        # my.virtualisation.containers.guests -- yoga, today, which builds them in its
        # own file. Listing them here made `nix flake check` try to build a
        # bootable system for a machine with no root filesystem and fail, and
        # forced a `self` reference to thread them back into yoga.
        #
        # Their images are reachable as packages.<system>.role-image-<name>.
        yoga = import ./systems/yoga {
          inherit mynixos yoga-kernel;
        };
        ads-dev1 = import ./systems/ads-dev1 { inherit mynixos team; };
        skyspy-dev = import ./systems/skyspy-dev { inherit mynixos; };

        # TODO: move to mynixos Installer ISO
        installer-iso = lib.nixosSystem {
          system = "x86_64-linux";
          modules = [ ./installer ];
          specialArgs = { inherit (mynixos) inputs; };
        };
      };

      # macOS hosts.
      darwinConfigurations = {
        "aether5d-dev" = import ./systems/aether5d-dev { inherit mynixos; };
      };

      # TODO: move to mynixos
      # Packages
      packages.x86_64-linux = {
        # Installer ISO package
        installer-iso = self.nixosConfigurations.installer-iso.config.system.build.isoImage;
        # The account balancer as ads-dev1 installs it: ads-dev1's pkgs carry
        # the herdr overlay, so this is the same derivation.
        account-balance = self.nixosConfigurations.ads-dev1.pkgs.callPackage ./pkgs/account-balance { };
        # prompt-terms: a UserPromptSubmit hook, a prompt's uncommon words looked up in docs, decisions, memory.
        prompt-terms = pkgs.callPackage ./pkgs/prompt-terms { };
      }
      // (
        # The container roles, as images. They are not nixosConfigurations (see
        # the comment there), so this is what keeps `nix build` able to reach
        # one -- which is how a role is inspected without running it. Derived
        # from what yoga actually declares, so a role cannot be exposed here
        # and not run, or run and not exposed.
        let
          roles = self.nixosConfigurations.yoga.config.my.virtualisation.containers.guests;
        in
        lib.listToAttrs (
          map
            (role: {
              name = "role-image-${role.name}";
              # A system guest builds its image; an image guest IS one.
              value = if role.system != null then role.system.config.system.build.image else role.image;
            })
            roles
        )
      );

      checks.x86_64-linux = {
        # account-balance against a stub herdr and fixture usage files: keying
        # by <session>/<pane>, --session on every call, held sessions, pools,
        # stale usage and the lock (pkgs/account-balance/test/check.sh).
        account-balance = pkgs.callPackage ./pkgs/account-balance/check.nix { };
        # prompt-terms on a fake tree: terms, trust order, 15 lines, counts only, no secrets, 2 s.
        prompt-terms = pkgs.callPackage ./pkgs/prompt-terms/check.nix { };

        # account-balance keeps moves.log and the rest in
        # ~/.local/state/account-balance, and /home is tmpfs: one of logger's
        # persisted directories on ads-dev1 must cover it, or the log vanishes
        # on reboot.
        account-balance-persisted = check.persisted-covers {
          name = "account-balance-persisted";
          host = "ads-dev1";
          target = ".local/state/account-balance";
          dirs = persistedDirs self.nixosConfigurations.ads-dev1.config;
        };

        # mynixos's status-line recorder and the balancer agree on
        # usage-latest.json: the real statusLine command from ads-dev1's merged
        # Claude settings writes a reading that `account-balance usage` reads as
        # a numeric 5-hour % of age 0.
        account-balance-statusline = pkgs.callPackage ./pkgs/account-balance/statusline-check.nix {
          balancer = self.packages.x86_64-linux.account-balance;
          hmConfig = self.nixosConfigurations.ads-dev1.config.home-manager.users.logger;
        };

        # CLAUDE.md is exactly its byte budget in budgets.toml (at most 4096):
        # a pointer to the Nix rules plus flake's deltas (decision 0180).
        instructions-size = import ./checks/instructions-size.nix
          { inherit (pkgs) runCommand; }
          { claudeMd = ./CLAUDE.md; budgets = ./budgets.toml; };


        # vogix reaches the hosts through flake's own `vogix` input: mynixos's
        # vogix input follows it (owner, 2026-11-28: vogix v1 comes onto the host
        # by this override, with no mynixos edits). Checks the lock's follows,
        # that both names resolve to one source, and that ads-dev1 and yoga
        # enable vogix and evaluate with it.
        vogix-v1-host = check.vogix-v1-host {
          own = self.inputs.vogix or null;
          follows = (builtins.fromJSON (builtins.readFile ./flake.lock)).nodes.mynixos.inputs.vogix or null;
          mynixosVogix = mynixos.inputs.vogix.outPath or null;
          hosts = lib.genAttrs [ "ads-dev1" "yoga" ] (h: {
            vogix = self.nixosConfigurations.${h}.config.home-manager.users.logger.programs.vogix.enable;
            drvPath = self.nixosConfigurations.${h}.config.system.build.toplevel.drvPath;
          });
        };

      }
      # Each NixOS host's Nix trusts root only (security finding S2a, extended
      # to every host by the owner's yes via lead-myoslabs, 2026-11-28).
      // lib.genAttrs' [ "yoga" "ads-dev1" "skyspy-dev" ] (h: lib.nameValuePair "trusted-users-${h}"
        (check.trusted-users { host = h; trusted = self.nixosConfigurations.${h}.config.nix.settings.trusted-users; }))
      # Each NixOS host booted in its own VM (BR1g, decisions/0248 Changes): red
      # on an ordering cycle, an inactive local-fs or home-manager, a missing
      # bind, or any failed unit. KVM; Nix's cache skips an unchanged host, and
      # gate.sh builds these last, one at a time, at nice 19.
      // lib.genAttrs' [ "ads-dev1" "yoga" "skyspy-dev" ] (h: lib.nameValuePair "boot-${h}"
        (
          let c = self.nixosConfigurations.${h}; in
          pkgs.callPackage ./checks/boot-vm.nix { } {
            host = h;
            nixos = c;
            user = "logger";
            accounts = c.config.my.users.logger.apps.ai.tools.claude-code.accounts or [ ];
            extraModules = lib.optional (h == "yoga") ./checks/fixtures/yoga-radicle-identity.nix
              ++ lib.optional (h == "ads-dev1") ./checks/fixtures/ads-dev1-claude-accounts.nix;
          }
        ))
      # cargo-gc in the user's profile on ads-dev1 and yoga (CG2f).
      // lib.genAttrs' [ "ads-dev1" "yoga" ] (h: lib.nameValuePair "cargo-gc-${h}"
        (check.home-package { host = h; name = "cargo-gc"; packages = self.nixosConfigurations.${h}.config.home-manager.users.logger.home.packages; }))
      # poppler-utils (pdftoppm, pdftotext) in the user's profile on ads-dev1: the Read tool reads a PDF as pages.
      // {
        poppler-utils-ads-dev1 = check.home-package { host = "ads-dev1"; name = "poppler-utils"; packages = self.nixosConfigurations.ads-dev1.config.home-manager.users.logger.home.packages; };
      }
      # No boot ordering cycle through local-fs.target on any NixOS host
      # (decisions/0248; the ads-dev1 gen 49 regression, BR1b).
      // lib.genAttrs' [ "yoga" "ads-dev1" "skyspy-dev" ] (h: lib.nameValuePair "boot-order-${h}"
        (
          let c = self.nixosConfigurations.${h}.config; in
          check.boot-order { host = h; mounts = c.systemd.mounts; services = c.systemd.services; }
        ))
      // {

        # ads-dev1's account binds (decision 0209), from mynixos (row BM3).
        claude-accounts-file-ads-dev1 = check.claude-accounts-file (
          let cc = self.nixosConfigurations.ads-dev1.config.my.users.logger.apps.ai.tools.claude-code; in {
            host = "ads-dev1";
            home = "/home/logger";
            file = cc.accountsFile;
            accounts = cc.accounts;
            retired = cc.retiredAccounts;
          }
        );

        # One writer per monitor rule on ads-dev1 (D1a): mynixos's hl.monitor for
        # the AW3225QF, once, with bitdepth 10, cm hdr and vrr; vogix emits none.
        monitor-one-writer-ads-dev1 = check.monitor-one-writer {
          host = "ads-dev1";
          lua = self.nixosConfigurations.ads-dev1.config.home-manager.users.logger.xdg.configFile."hypr/hyprland.lua".text;
          output = "desc:Dell Inc. AW3225QF";
          vogixLayout =
            let b = self.nixosConfigurations.ads-dev1.config.home-manager.users.logger.programs.vogix.desktop.display.baseline or null; in
            if b == null then { } else b.layout or { };
        };

        # vogix's `display export-nix` output, from vogix's own fixture, is a
        # mynixos display config that resolves back to itself; a bad key and an
        # out-of-range value are refused (D1X-b; no mynixos edit).
        display-export-nix = check.display-export-nix {
          fixture = self.inputs.vogix.packages.x86_64-linux.vogix-export-nix-fixture or null;
          inherit evalHost;
        };

        # The owner's 32 TB data disk on ads-dev1 (DATA1).
        data-disk-ads-dev1 = check.data-disk {
          host = "ads-dev1";
          inherit (self.nixosConfigurations.ads-dev1.config) fileSystems;
          where = "/home/logger/data";
          uuid = "370f83d6-d4e4-4a48-ab7f-b739ba02d6ff";
        };

        # LD3: ads-dev1's P0 generation (decisions 0276/0279).
        desktop-p0-ads-dev1 =
          let c = self.nixosConfigurations.ads-dev1.config; in
          check.desktop-p0 {
            host = "ads-dev1";
            perf = c.my.performance or { };
            theme = c.home-manager.users.logger.programs.vogix.appearance.theme or null;
            expect = {
              allowedCPUs = "0-7,64-71";
              dataUuid = "370f83d6-d4e4-4a48-ab7f-b739ba02d6ff";
              maxMebibytes = 256;
              buildPaths = [ "/home/logger/Code/logger/.build" ];
              theme = "aware";
            };
          };

        # boot-vm's verdict on fixture reports: red unless state running (BR1m).
        boot-vm-verdict = pkgs.callPackage ./checks/boot-vm-verdict.nix { };

        # Every check above fails in its own build, never at evaluation, which
        # would stop `nix flake check` before the rest report. Each case gives a
        # check data that must fail it (checks/fail-in-build.nix).
        checks-fail-in-build = check.fail-in-build {
          account-balance-persisted = check.persisted-covers {
            name = "account-balance-persisted";
            host = "fixture";
            target = ".local/state/account-balance";
            dirs = [ ".cache" ];
          };
          vogix-v1-host = check.vogix-v1-host {
            own = null;
            follows = "vogix";
            mynixosVogix = null;
            hosts = { };
          };
          trusted-users = check.trusted-users { host = "fixture"; trusted = [ "root" "@wheel" ]; };
          desktop-p0 = check.desktop-p0 { host = "fixture"; perf = { }; theme = null; expect = { allowedCPUs = "0"; dataUuid = "u"; maxMebibytes = 1; buildPaths = [ ]; theme = "aware"; }; };
          home-package = check.home-package { host = "fixture"; name = "x"; packages = [ ]; };
          data-disk = check.data-disk { host = "fixture"; fileSystems = { }; where = "/x"; uuid = "u"; };
          boot-order = check.boot-order { host = "fixture"; mounts = [{ where = "/x"; wantedBy = [ "local-fs.target" ]; after = [ "prep.service" ]; }]; services.prep = { }; };
          display-export-nix = check.display-export-nix { fixture = null; inherit evalHost; };
          monitor-one-writer = check.monitor-one-writer { host = "fixture"; lua = ""; output = "x"; };
          claude-accounts-file = check.claude-accounts-file { host = "fixture"; home = "/home/x"; file = "/nix/store/x"; accounts = [ ]; retired = [ ]; };
          instructions-size = import ./checks/instructions-size.nix { inherit (pkgs) runCommand; } {
            claudeMd = builtins.toFile "CLAUDE.md" "over a ten-byte budget";
            budgets = builtins.toFile "budgets.toml" "[docs]\nclaude_md_bytes = 10\n";
          };
          account-balance-statusline = pkgs.callPackage ./pkgs/account-balance/statusline-check.nix {
            balancer = self.packages.x86_64-linux.account-balance;
            hmConfig = { home.activation = { }; home.activationPackage = null; };
          };
        };
      };
    };
}
