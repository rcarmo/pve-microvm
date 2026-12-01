# Stop and remove only the guest created by the calling benchmark or runner.
use strict;
use warnings;
use PVE::API2::Qemu (); # Load the same dependencies as qm, including HA configuration.

my ($vmid, $name) = @ARGV;
die "invalid disposable guest identity\n"
    unless @ARGV == 2 && $vmid =~ /\A[0-9]+\z/ && $name =~ /\Amicrovm-(?:bench|run)-[0-9a-f]{32}\z/;

PVE::RPCEnvironment->setup_default_cli_env();
PVE::QemuConfig->lock_config($vmid, sub {
    # Check the current local config under the native lock. The name includes
    # a random token written by create/clone itself, not a shared tag.
    my $conf = PVE::QemuConfig->load_config($vmid);
    die "VM $vmid no longer matches the disposable guest\n"
        if ($conf->{name} // '') ne $name || $conf->{template};
    PVE::QemuConfig->check_lock($conf);
    PVE::QemuConfig->check_protection($conf, "cannot clean up VM $vmid");
    die "VM $vmid is HA-managed\n" if PVE::HA::Config::service_is_configured("vm:$vmid");
    PVE::ReplicationConfig->new()->check_for_existing_jobs($vmid);

    my $storecfg = PVE::Storage::config();
    # vm_stop takes the same lock reentrantly in this process. Do not fork qm,
    # which would need to acquire the lock again in a separate worker.
    PVE::QemuServer::vm_stop($storecfg, $vmid) if PVE::QemuServer::check_running($vmid);
    die "VM $vmid is still running\n" if PVE::QemuServer::check_running($vmid);
    PVE::GuestID::register_used_id($vmid) if PVE::GuestID->can('register_used_id');

    # Match the non-purge qm destroy path. Keep the ID reserved until VM
    # permissions and firewall configuration have also been removed.
    PVE::QemuServer::destroy_vm($storecfg, $vmid, 0, { lock => 'destroyed' }, 0);
    PVE::AccessControl::remove_vm_access($vmid);
    PVE::Firewall::remove_vmfw_conf($vmid);
    PVE::QemuConfig->destroy_config($vmid);
});
