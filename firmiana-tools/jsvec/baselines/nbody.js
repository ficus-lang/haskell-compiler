// JS-c3 baseline of firmiana-tests/jsvec-bench/nbody.fmn: the same operations in the same order on Float64Arrays
'use strict';
const solarMass = 4 * Math.PI * Math.PI, daysPerYear = 365.24, steps = 1000000, dt = 0.01;
const bodies = [
  [0, 0, 0, 0, 0, 0, 1],
  [4.8414314424647209, -1.16032004402742839, -0.103622044471123109, 0.00166007664274403694, 0.00769901118419740425, -0.0000690460016972063023, 0.000954791938424326609],
  [8.34336671824457987, 4.12479856412430479, -0.403523417114321381, -0.00276742510726862411, 0.00499852801234917238, 0.0000230417297573763929, 0.000285885980666130812],
  [12.894369562139131, -15.1111514016986312, -0.223307578892655734, 0.00296460137564761618, 0.0023784717395948095, -0.0000296589568540237556, 0.0000436624404335156298],
  [15.3796971148509165, -25.9193146099879641, 0.179258772950371181, 0.00268067772490389322, 0.00162824170038242295, -0.000095159225451971587, 0.0000515138902046611451],
];
const m = Float64Array.from(bodies.map(b => b[6] * solarMass));
const pos = Float64Array.from(bodies.flatMap(b => b.slice(0, 3)));
const vel = Float64Array.from(bodies.flatMap(b => b.slice(3, 6).map(x => x * daysPerYear)));
for (let k = 0; k < 3; k++) {
  let p = 0;
  for (let i = 0; i <= 4; i++) p = p + vel[3 * i + k] * m[i];
  vel[k] = -p / solarMass;
}
function energy() {
  let e = 0;
  for (let i = 0; i <= 4; i++) {
    e = e + 0.5 * m[i] * (vel[3 * i] * vel[3 * i] + vel[3 * i + 1] * vel[3 * i + 1] + vel[3 * i + 2] * vel[3 * i + 2]);
    for (let j = i + 1; j <= 4; j++) {
      const dx = pos[3 * i] - pos[3 * j], dy = pos[3 * i + 1] - pos[3 * j + 1], dz = pos[3 * i + 2] - pos[3 * j + 2];
      e = e - m[i] * m[j] / Math.sqrt(dx * dx + dy * dy + dz * dz);
    }
  }
  return e;
}
const before = energy();
for (let n = 0; n < steps; n++) {
  for (let i = 0; i < 5; i++) {
    for (let j = i + 1; j < 5; j++) {
      const dx = pos[3 * i] - pos[3 * j], dy = pos[3 * i + 1] - pos[3 * j + 1], dz = pos[3 * i + 2] - pos[3 * j + 2];
      const d2 = dx * dx + dy * dy + dz * dz, mag = dt / (d2 * Math.sqrt(d2));
      const mi = m[i] * mag, mj = m[j] * mag;
      vel[3 * i] = vel[3 * i] - dx * mj; vel[3 * i + 1] = vel[3 * i + 1] - dy * mj; vel[3 * i + 2] = vel[3 * i + 2] - dz * mj;
      vel[3 * j] = vel[3 * j] + dx * mi; vel[3 * j + 1] = vel[3 * j + 1] + dy * mi; vel[3 * j + 2] = vel[3 * j + 2] + dz * mi;
    }
  }
  for (let k = 0; k < 15; k++) pos[k] = pos[k] + dt * vel[k];
}
console.log(String(before) + '\n' + String(energy()));
