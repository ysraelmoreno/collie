module.exports = {
  preset: 'ts-jest',
  // @nestjs 12 is ESM-only; tsconfig uses module nodenext. ts-jest warns about hybrid module kinds (151002) though it works.
  transform: { '^.+\\.ts$': ['ts-jest', { diagnostics: { ignoreCodes: [151002] } }] },
  testEnvironment: 'node',
  rootDir: '.',
  // no 'roots': a fresh tree has no test/ folder and jest refuses a missing root.
  testPathIgnorePatterns: ['/node_modules/', '/dist/', '/coverage/'],
  testRegex: '.*\\.(spec|e2e-spec)\\.ts$',
  moduleFileExtensions: ['ts', 'js', 'json'],
  collectCoverageFrom: ['src/**/*.ts', '!src/main.ts', '!src/**/*.spec.ts'],
  coverageDirectory: 'coverage',
};
