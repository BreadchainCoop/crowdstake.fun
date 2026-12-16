/** Local alpha release gate. No network has an approved Safe provisioning manifest yet.
 * Keep this closed until the Safe co-owner, immutable custody wiring, and same-chain
 * infrastructure have been verified. There is deliberately no legacy fallback.
 */
export const ALPHA_DEPLOYMENT_BLOCKED = true;
export const ALPHA_DEPLOYMENT_NOTICE =
  "Alpha deployments are paused while the BREAD co-owner Safe and joint-approval setup are verified. No instance will be created with a single admin.";

export function assertAlphaDeploymentReady(): void {
  if (ALPHA_DEPLOYMENT_BLOCKED) throw new Error(ALPHA_DEPLOYMENT_NOTICE);
}
