// Fixed rule set. ESLint 8 on purpose: it is the last line that reads .eslintrc files.
module.exports = {
  root: true,
  parser: '@typescript-eslint/parser',
  parserOptions: { project: './tsconfig.json', tsconfigRootDir: __dirname, sourceType: 'module' },
  plugins: ['@typescript-eslint'],
  extends: ['eslint:recommended', 'plugin:@typescript-eslint/recommended-type-checked'],
  env: { node: true, jest: true, es2022: true },
  ignorePatterns: ['dist', 'coverage', 'node_modules', '*.cjs', '*.js'],
  rules: {
    complexity: ['error', 12],
    eqeqeq: ['error', 'always'],
    'no-console': 'warn',
    'no-var': 'error',
    'prefer-const': 'error',
    '@typescript-eslint/no-explicit-any': 'error',
    '@typescript-eslint/explicit-function-return-type': ['warn', { allowExpressions: true }],
    '@typescript-eslint/no-unused-vars': ['error', { argsIgnorePattern: '^_' }],
  },
};
